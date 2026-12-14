import Foundation
import XCTest
@testable import HeedAgent

/// A keychain the test controls; records every lookup.
final class FakeKeychain: KeychainReading, @unchecked Sendable {
    var secret: Data?
    var error: (any Error)?
    private(set) var lookups: [(service: String, account: String)] = []

    func readPassword(service: String, account: String) throws -> Data? {
        lookups.append((service, account))
        if let error { throw error }
        return secret
    }
}

/// Tests for the Keychain-only provider. The chained provider (env, file,
/// Keychain) is covered in `ChainedApiKeyProviderTests`.
final class KeychainApiKeyProviderTests: XCTestCase {
    private let keychain = FakeKeychain()

    func testReadsKeyFromTheHeedKeychainItem() throws {
        keychain.secret = Data("abc123".utf8)
        let key = try KeychainApiKeyProvider(reader: keychain).apiKey()
        XCTAssertEqual(key, "abc123")
        XCTAssertEqual(keychain.lookups.count, 1)
        XCTAssertEqual(keychain.lookups.first?.service, "org.dempsay.heed.agent")
        XCTAssertEqual(keychain.lookups.first?.account, "api-key")
    }

    func testTrimsSurroundingWhitespace() throws {
        keychain.secret = Data("  abc123\n".utf8)
        XCTAssertEqual(try KeychainApiKeyProvider(reader: keychain).apiKey(), "abc123")
    }

    func testMissingItemThrowsKeyMissingWithoutAnyFallback() {
        keychain.secret = nil
        XCTAssertThrowsError(try KeychainApiKeyProvider(reader: keychain).apiKey()) { error in
            guard case ApiKeyError.keyMissing(let service, let account) = error else {
                return XCTFail("expected keyMissing, got \(error)")
            }
            XCTAssertEqual(service, "org.dempsay.heed.agent")
            XCTAssertEqual(account, "api-key")
        }
        // The Keychain is the only source consulted; nothing else is tried.
        XCTAssertEqual(keychain.lookups.count, 1)
    }

    func testEmptyOrNonTextSecretIsMalformed() {
        for secret in [Data(), Data("  \n".utf8), Data([0xFF, 0xFE, 0xFD])] {
            keychain.secret = secret
            XCTAssertThrowsError(try KeychainApiKeyProvider(reader: keychain).apiKey()) { error in
                guard case ApiKeyError.keyMalformed = error else {
                    return XCTFail("expected keyMalformed, got \(error)")
                }
            }
        }
    }

    func testKeychainFailurePropagates() {
        keychain.error = ApiKeyError.keychainUnavailable(status: -25293)
        XCTAssertThrowsError(try KeychainApiKeyProvider(reader: keychain).apiKey()) { error in
            guard case ApiKeyError.keychainUnavailable(let status) = error else {
                return XCTFail("expected keychainUnavailable, got \(error)")
            }
            XCTAssertEqual(status, -25293)
        }
    }

    func testCustomServiceAndAccountAreUsed() throws {
        keychain.secret = Data("k".utf8)
        _ = try KeychainApiKeyProvider(reader: keychain, service: "svc", account: "acct").apiKey()
        XCTAssertEqual(keychain.lookups.first?.service, "svc")
        XCTAssertEqual(keychain.lookups.first?.account, "acct")
    }
}
