import Foundation
import Security

/// Supplies the shared API key sent as `X-Heed-Api-Key` on every request.
public protocol ApiKeyProviding: Sendable {
    /// Returns the current API key, or throws `ApiKeyError`.
    func apiKey() throws -> String
}

/// Why the API key could not be read.
public enum ApiKeyError: Error {
    /// The Keychain has no API key item for the service/account.
    case keyMissing(service: String, account: String)

    /// The Keychain refused or failed the lookup (`OSStatus` attached).
    case keychainUnavailable(status: Int32)

    /// The Keychain item exists but is empty or not UTF-8 text.
    case keyMalformed
}

/// Reads one generic-password item from a keychain. Abstracted so key
/// handling is unit-testable without touching the real Keychain.
public protocol KeychainReading: Sendable {
    /// Returns the item's secret bytes, or nil when no item exists. Throws
    /// `ApiKeyError.keychainUnavailable` for any other failure.
    func readPassword(service: String, account: String) throws -> Data?
}

/// The real login Keychain, read through the Security framework.
public struct SecurityKeychainReader: KeychainReading {
    public init() {}

    public func readPassword(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            return item as? Data
        case errSecItemNotFound:
            return nil
        default:
            throw ApiKeyError.keychainUnavailable(status: status)
        }
    }
}

/// Reads the API key from the macOS Keychain. There is deliberately no
/// plaintext-file fallback: if the Keychain has no key, the lookup fails.
/// Store it with
/// `security add-generic-password -s org.dempsay.heed.agent -a api-key -w`.
/// In production the agent uses `ChainedApiKeyProvider`, which tries the
/// environment and a 0600 file before this provider; the Keychain is the
/// last resort because reading or changing it can trip endpoint-security
/// tooling on managed machines.
public struct KeychainApiKeyProvider: ApiKeyProviding {
    private let reader: any KeychainReading
    private let service: String
    private let account: String

    /// Creates a provider. `reader`, `service`, and `account` are
    /// injectable for tests.
    public init(reader: any KeychainReading = SecurityKeychainReader(),
                service: String = HeedDefaults.keychainService,
                account: String = HeedDefaults.keychainAccount) {
        self.reader = reader
        self.service = service
        self.account = account
    }

    public func apiKey() throws -> String {
        guard let data = try reader.readPassword(service: service, account: account) else {
            throw ApiKeyError.keyMissing(service: service, account: account)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ApiKeyError.keyMalformed
        }
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ApiKeyError.keyMalformed }
        return key
    }
}

/// Reads the API key from the first source that supplies a non-empty value:
/// the `HEED_API_KEY` environment variable, then the file
/// `~/.config/heed/api-key` (used only when owned by the current user with
/// mode `0600`), then the macOS Keychain. The Keychain is consulted last
/// because reading or changing it can trip endpoint-security tooling on
/// managed machines. The first successful key is cached, so the Keychain is
/// touched at most once per process and never when the environment or file
/// supplied the key.
///
/// A not-found outcome (no key in any source) is also remembered, but only
/// briefly: retries are rate-limited to one lookup per
/// `notFoundRetryInterval` (60 seconds by default). An unconfigured machine
/// therefore polls the Keychain at most once a minute instead of on every
/// request, and a key configured after startup is picked up on the next
/// call once the interval has elapsed — no restart required.
public struct ChainedApiKeyProvider: ApiKeyProviding {
    /// Environment variable holding the key.
    public static let environmentVariable = "HEED_API_KEY"

    /// File consulted after the environment variable.
    public static let keyFileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/heed/api-key", isDirectory: false)

    /// Default wait between Keychain retries after a not-found outcome.
    public static let defaultNotFoundRetryInterval: TimeInterval = 60

    private let environment: [String: String]
    private let fileURL: URL
    private let keychain: any ApiKeyProviding
    private let fileAttributes: @Sendable (URL) throws -> [FileAttributeKey: Any]
    private let fileContents: @Sendable (URL) throws -> Data
    private let log: @Sendable (String) -> Void
    private let notFoundRetryInterval: TimeInterval
    private let cache = KeyCache()

    private final class KeyCache: @unchecked Sendable {
        let lock = NSLock()
        var value: String?
        /// The most recent not-found error, or nil when the last lookup
        /// succeeded or no lookup has happened yet.
        var lastNotFound: (any Error)?
        /// When the last not-found outcome was recorded.
        var lastNotFoundAt: Date?
    }

    /// Creates a provider. Every seam is injectable for tests; the defaults
    /// are the production sources. `notFoundRetryInterval` bounds how often
    /// the Keychain is re-queried after a not-found outcome.
    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                fileURL: URL = ChainedApiKeyProvider.keyFileURL,
                keychain: any ApiKeyProviding = KeychainApiKeyProvider(),
                fileAttributes: (@Sendable (URL) throws -> [FileAttributeKey: Any])? = nil,
                fileContents: (@Sendable (URL) throws -> Data)? = nil,
                log: (@Sendable (String) -> Void)? = nil,
                notFoundRetryInterval: TimeInterval = ChainedApiKeyProvider.defaultNotFoundRetryInterval) {
        self.environment = environment
        self.fileURL = fileURL
        self.keychain = keychain
        self.fileAttributes = fileAttributes ?? {
            try FileManager.default.attributesOfItem(atPath: $0.path)
        }
        self.fileContents = fileContents ?? { try Data(contentsOf: $0) }
        self.log = log ?? { _ in }
        self.notFoundRetryInterval = notFoundRetryInterval
    }

    public func apiKey() throws -> String {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let cached = cache.value { return cached }
        if let lastNotFound = cache.lastNotFound,
           let lastNotFoundAt = cache.lastNotFoundAt,
           Date().timeIntervalSince(lastNotFoundAt) < notFoundRetryInterval {
            // Still inside the retry window: re-throw the remembered
            // not-found without touching the Keychain again.
            throw lastNotFound
        }
        do {
            let key = try resolve()
            cache.value = key
            cache.lastNotFound = nil
            cache.lastNotFoundAt = nil
            return key
        } catch let error as ApiKeyError {
            if case .keyMissing = error {
                // Remember the not-found outcome so repeated calls do not
                // re-query the Keychain until the retry interval elapses.
                cache.lastNotFound = error
                cache.lastNotFoundAt = Date()
            }
            throw error
        }
    }

    private func resolve() throws -> String {
        if let key = trimmed(environment[Self.environmentVariable] ?? "") {
            return key
        }
        if let key = readFile() {
            return key
        }
        return try keychain.apiKey()
    }

    /// Returns the trimmed file key, or nil when the file is absent, has an
    /// unsafe owner or mode, or is empty. Never logs the key itself.
    private func readFile() -> String? {
        do {
            let attributes = try fileAttributes(fileURL)
            guard let owner = attributes[.ownerAccountID] as? UInt32,
                  owner == getuid(),
                  let mode = attributes[.posixPermissions] as? Int,
                  mode == 0o600 else {
                log("skipping \(fileURL.path): must be owned by the current user with mode 0600")
                return nil
            }
            let data = try fileContents(fileURL)
            guard let text = String(data: data, encoding: .utf8) else {
                log("skipping \(fileURL.path): not UTF-8 text")
                return nil
            }
            return trimmed(text)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // A missing file is the normal "not configured here" case.
            return nil
        } catch {
            // Any other read failure (permissions, I/O) is worth a warning;
            // fall through to the Keychain either way.
            log("skipping \(fileURL.path): \(error)")
            return nil
        }
    }

    private func trimmed(_ text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }
}
