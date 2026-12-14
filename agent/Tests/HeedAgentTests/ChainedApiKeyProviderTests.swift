import Foundation
import XCTest
@testable import HeedAgent

private func realAttributesForTest(_ url: URL) throws -> [FileAttributeKey: Any] {
    try FileManager.default.attributesOfItem(atPath: url.path)
}

private final class WarningLog: @unchecked Sendable {
    var messages: [String] = []
}

/// An `ApiKeyProviding` the test controls; records every call.
final class FakeApiKeyProvider: ApiKeyProviding, @unchecked Sendable {
    var key: String?
    var error: (any Error)?
    private(set) var calls = 0

    init(key: String? = nil, error: (any Error)? = nil) {
        self.key = key
        self.error = error
    }

    func apiKey() throws -> String {
        calls += 1
        if let error { throw error }
        guard let key else {
            throw ApiKeyError.keyMissing(service: "fake", account: "fake")
        }
        return key
    }
}

/// Tests for the chained provider: env, then 0600 file, then Keychain.
final class ChainedApiKeyProviderTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("heed-chain-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Writes a key file with the given mode and returns its URL.
    private func writeFile(_ contents: String, mode: Int = 0o600) throws -> URL {
        let url = directory.appendingPathComponent("api-key")
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    func testEnvironmentWinsOverFileAndKeychain() throws {
        let url = try writeFile("filekey")
        let keychain = FakeApiKeyProvider(key: "chainkey")
        let provider = ChainedApiKeyProvider(
            environment: ["HEED_API_KEY": "envkey"],
            fileURL: url,
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) })
        XCTAssertEqual(try provider.apiKey(), "envkey")
        XCTAssertEqual(keychain.calls, 0)
    }

    func testFileWinsOverKeychain() throws {
        let url = try writeFile("filekey")
        let keychain = FakeApiKeyProvider(key: "chainkey")
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: url,
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) })
        XCTAssertEqual(try provider.apiKey(), "filekey")
        XCTAssertEqual(keychain.calls, 0)
    }

    func testKeychainIsLastResort() throws {
        let url = directory.appendingPathComponent("missing")
        let warnings = WarningLog()
        let keychain = FakeApiKeyProvider(key: "chainkey")
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: url,
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) },
            log: { warnings.messages.append($0) })
        XCTAssertEqual(try provider.apiKey(), "chainkey")
        XCTAssertEqual(keychain.calls, 1)
        XCTAssertEqual(warnings.messages, [], "a missing file is the normal case and must stay silent")
    }

    func testEmptyOrWhitespaceValuesFallThrough() throws {
        let url = try writeFile("  filekey\n")
        let keychain = FakeApiKeyProvider(key: "chainkey")
        let provider = ChainedApiKeyProvider(
            environment: ["HEED_API_KEY": "   \n"],
            fileURL: url,
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) })
        XCTAssertEqual(try provider.apiKey(), "filekey")

        let emptyFile = try writeFile("   ")
        let keychain2 = FakeApiKeyProvider(key: "chainkey")
        let provider2 = ChainedApiKeyProvider(
            environment: ["HEED_API_KEY": ""],
            fileURL: emptyFile,
            keychain: keychain2,
            fileAttributes: { try realAttributesForTest($0) })
        XCTAssertEqual(try provider2.apiKey(), "chainkey")
        XCTAssertEqual(keychain2.calls, 1)
    }

    func testFileWithWrongModeIsSkippedWithWarning() throws {
        let url = try writeFile("filekey", mode: 0o644)
        let warnings = WarningLog()
        let keychain = FakeApiKeyProvider(key: "chainkey")
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: url,
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) },
            log: { warnings.messages.append($0) })
        XCTAssertEqual(try provider.apiKey(), "chainkey")
        XCTAssertEqual(keychain.calls, 1)
        XCTAssertEqual(warnings.messages.count, 1)
        XCTAssertFalse(warnings.messages[0].contains("filekey"), "the key itself must never be logged")
    }

    func testFileWithWrongOwnerIsSkipped() throws {
        let url = try writeFile("filekey")
        let keychain = FakeApiKeyProvider(key: "chainkey")
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: url,
            keychain: keychain,
            fileAttributes: { url in
                var attributes = try realAttributesForTest(url)
                attributes[.ownerAccountID] = UInt32(getuid() + 1)
                return attributes
            })
        XCTAssertEqual(try provider.apiKey(), "chainkey")
        XCTAssertEqual(keychain.calls, 1)
    }

    func testKeychainIsNotTouchedWhenCached() throws {
        let warnings = WarningLog()
        let keychain = FakeApiKeyProvider(key: "chainkey")
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: directory.appendingPathComponent("missing"),
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) },
            log: { warnings.messages.append($0) })
        XCTAssertEqual(try provider.apiKey(), "chainkey")
        XCTAssertEqual(try provider.apiKey(), "chainkey")
        XCTAssertEqual(keychain.calls, 1)
        XCTAssertEqual(warnings.messages, [], "a missing file is the normal case and must stay silent")
    }

    func testKeychainFailurePropagatesWhenNothingElseHasAKey() {
        let keychain = FakeApiKeyProvider(error: ApiKeyError.keyMissing(service: "s", account: "a"))
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: directory.appendingPathComponent("missing"),
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) })
        XCTAssertThrowsError(try provider.apiKey())
    }

    func testFileReadErrorIsLoggedAndFallsThrough() throws {
        // A file that exists with safe attributes but whose contents cannot
        // be read (here: the seam throws) must warn, not stay silent.
        let url = try writeFile("filekey")
        let warnings = WarningLog()
        let keychain = FakeApiKeyProvider(key: "chainkey")
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: url,
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) },
            fileContents: { _ in throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) },
            log: { warnings.messages.append($0) })
        XCTAssertEqual(try provider.apiKey(), "chainkey")
        XCTAssertEqual(keychain.calls, 1)
        XCTAssertEqual(warnings.messages.count, 1)
        XCTAssertFalse(warnings.messages[0].contains("filekey"), "the key itself must never be logged")
    }

    func testNotFoundIsRateLimitedAndNotReQueriedWithinTheInterval() throws {
        let keychain = FakeApiKeyProvider(key: nil)
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: directory.appendingPathComponent("missing"),
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) },
            notFoundRetryInterval: 30)
        for _ in 0..<5 {
            XCTAssertThrowsError(try provider.apiKey()) { error in
                guard case ApiKeyError.keyMissing = error else {
                    return XCTFail("expected keyMissing, got \(error)")
                }
            }
        }
        XCTAssertEqual(keychain.calls, 1, "not-found must be remembered; the Keychain is queried once per interval")
    }

    func testKeyConfiguredAfterNotFoundIsPickedUpOnceTheIntervalElapses() throws {
        let keychain = FakeApiKeyProvider(key: nil)
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: directory.appendingPathComponent("missing"),
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) },
            notFoundRetryInterval: 0.05)
        XCTAssertThrowsError(try provider.apiKey())
        XCTAssertEqual(keychain.calls, 1)
        // A key appears after startup; once the retry window passes, the
        // next call re-queries and succeeds without a restart.
        keychain.key = "latekey"
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(try provider.apiKey(), "latekey")
        XCTAssertEqual(keychain.calls, 2)
        // The success is cached like any other key.
        XCTAssertEqual(try provider.apiKey(), "latekey")
        XCTAssertEqual(keychain.calls, 2)
    }

    func testKeychainUnavailableIsNotCachedAsNotFound() throws {
        // Only keyMissing is remembered; transient Keychain failures are
        // retried on every call so recovery is immediate.
        let keychain = FakeApiKeyProvider(error: ApiKeyError.keychainUnavailable(status: -25293))
        let provider = ChainedApiKeyProvider(
            environment: [:],
            fileURL: directory.appendingPathComponent("missing"),
            keychain: keychain,
            fileAttributes: { try realAttributesForTest($0) },
            notFoundRetryInterval: 30)
        for _ in 0..<3 {
            XCTAssertThrowsError(try provider.apiKey())
        }
        XCTAssertEqual(keychain.calls, 3, "keychainUnavailable must not be rate-limited")
    }
}
