import Foundation

/// Why the configured service base URL could not be used.
public enum ServiceURLError: Error, Equatable {
    /// The configured value is not a valid absolute `http`/`https` URL with
    /// a host (the `HEED_SERVICE_URL` environment variable or the
    /// `~/.config/heed/service-url` file).
    case invalid(value: String)
}

/// Resolves the service base URL from the first source that supplies one:
/// the `HEED_SERVICE_URL` environment variable, then the file
/// `~/.config/heed/service-url`, then the built-in default from
/// `HeedDefaults.serviceBaseURLString`. This lets a release binary copied to
/// another machine (e.g. the iMac) point at a different service without a
/// rebuild, while existing deployments keep working unchanged.
///
/// An explicitly configured but invalid value fails closed at startup rather
/// than silently falling back to the default address; a missing or
/// unreadable file is the normal "not configured here" case and falls
/// through to the next source.
public struct ServiceURLResolver: Sendable {
    /// Environment variable holding the base URL.
    public static let environmentVariable = "HEED_SERVICE_URL"

    /// File consulted after the environment variable.
    public static let urlFileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/heed/service-url", isDirectory: false)

    private let environment: [String: String]
    private let fileURL: URL
    private let fileAttributes: @Sendable (URL) throws -> [FileAttributeKey: Any]
    private let fileContents: @Sendable (URL) throws -> Data
    private let log: @Sendable (String) -> Void

    /// Creates a resolver. Every seam is injectable for tests; the defaults
    /// are the production sources.
    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                fileURL: URL = ServiceURLResolver.urlFileURL,
                fileAttributes: (@Sendable (URL) throws -> [FileAttributeKey: Any])? = nil,
                fileContents: (@Sendable (URL) throws -> Data)? = nil,
                log: (@Sendable (String) -> Void)? = nil) {
        self.environment = environment
        self.fileURL = fileURL
        self.fileAttributes = fileAttributes ?? {
            try FileManager.default.attributesOfItem(atPath: $0.path)
        }
        self.fileContents = fileContents ?? { try Data(contentsOf: $0) }
        self.log = log ?? { _ in }
    }

    /// Returns the effective base URL, or throws `ServiceURLError.invalid`
    /// when an explicitly configured value is not usable.
    public func resolve() throws -> URL {
        if let configured = trimmed(environment[Self.environmentVariable] ?? "") {
            return try validated(configured)
        }
        if let configured = readFile() {
            return try validated(configured)
        }
        return try validated(HeedDefaults.serviceBaseURLString)
    }

    /// Returns the trimmed file value, or nil when the file is absent,
    /// empty, or unreadable. Never treats a read failure as fatal.
    private func readFile() -> String? {
        do {
            _ = try fileAttributes(fileURL)
            let data = try fileContents(fileURL)
            guard let text = String(data: data, encoding: .utf8) else {
                log("skipping \(fileURL.path): not UTF-8 text")
                return nil
            }
            return trimmed(text)
        } catch let error as NSError
        where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            // A missing file is the normal "not configured here" case.
            return nil
        } catch {
            // Any other read failure (permissions, I/O) is worth a warning;
            // fall through to the default either way.
            log("skipping \(fileURL.path): \(error)")
            return nil
        }
    }

    private func validated(_ value: String) throws -> URL {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil,
              url.user == nil,
              url.password == nil else {
            throw ServiceURLError.invalid(value: value)
        }
        return url
    }

    private func trimmed(_ text: String) -> String? {
        let candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return candidate.isEmpty ? nil : candidate
    }
}
