import Foundation
import XCTest
@testable import HeedAgent

/// Reads real file attributes for the injected seam.
private func realAttributesForTest(_ url: URL) throws -> [FileAttributeKey: Any] {
    try FileManager.default.attributesOfItem(atPath: url.path)
}

/// Tests for the service base URL resolver: env, then file, then default.
final class ServiceURLResolverTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("heed-service-url-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Writes a URL file with the given contents and returns its URL.
    private func writeFile(_ contents: String) throws -> URL {
        let url = directory.appendingPathComponent("service-url")
        try Data(contents.utf8).write(to: url)
        return url
    }

    func testDefaultWhenNothingConfigured() throws {
        let missing = directory.appendingPathComponent("absent", isDirectory: false)
        let resolver = ServiceURLResolver(
            environment: [:],
            fileURL: missing,
            fileAttributes: { try realAttributesForTest($0) })
        let url = try resolver.resolve()
        XCTAssertEqual(url.absoluteString, HeedDefaults.serviceBaseURLString)
    }

    func testEnvironmentWinsOverFileAndDefault() throws {
        let url = try writeFile("http://file.example:1234")
        let resolver = ServiceURLResolver(
            environment: ["HEED_SERVICE_URL": "http://env.example:5678"],
            fileURL: url,
            fileAttributes: { try realAttributesForTest($0) })
        let resolved = try resolver.resolve()
        XCTAssertEqual(resolved.absoluteString, "http://env.example:5678")
    }

    func testFileWinsOverDefault() throws {
        let url = try writeFile("http://file.example:1234\n")
        let resolver = ServiceURLResolver(
            environment: [:],
            fileURL: url,
            fileAttributes: { try realAttributesForTest($0) })
        let resolved = try resolver.resolve()
        XCTAssertEqual(resolved.absoluteString, "http://file.example:1234")
    }

    func testInvalidEnvironmentValueFailsClosed() throws {
        let missing = directory.appendingPathComponent("absent", isDirectory: false)
        let resolver = ServiceURLResolver(
            environment: ["HEED_SERVICE_URL": "not a url"],
            fileURL: missing,
            fileAttributes: { try realAttributesForTest($0) })
        XCTAssertThrowsError(try resolver.resolve()) { error in
            XCTAssertEqual(error as? ServiceURLError, .invalid(value: "not a url"))
        }
    }

    func testInvalidFileValueFailsClosed() throws {
        let url = try writeFile("ftp://example.com")
        let resolver = ServiceURLResolver(
            environment: [:],
            fileURL: url,
            fileAttributes: { try realAttributesForTest($0) })
        XCTAssertThrowsError(try resolver.resolve()) { error in
            XCTAssertEqual(error as? ServiceURLError, .invalid(value: "ftp://example.com"))
        }
    }

    func testBlankEnvironmentValueFallsThroughToFile() throws {
        let url = try writeFile("http://file.example:1234")
        let resolver = ServiceURLResolver(
            environment: ["HEED_SERVICE_URL": "   \n"],
            fileURL: url,
            fileAttributes: { try realAttributesForTest($0) })
        let resolved = try resolver.resolve()
        XCTAssertEqual(resolved.absoluteString, "http://file.example:1234")
    }

    func testMissingFileFallsThroughToDefault() throws {
        let missing = directory.appendingPathComponent("absent", isDirectory: false)
        let resolver = ServiceURLResolver(
            environment: [:],
            fileURL: missing,
            fileAttributes: { try realAttributesForTest($0) })
        let resolved = try resolver.resolve()
        XCTAssertEqual(resolved.absoluteString, HeedDefaults.serviceBaseURLString)
    }

    func testHttpsSchemeAccepted() throws {
        let resolver = ServiceURLResolver(
            environment: ["HEED_SERVICE_URL": "https://heed.example:8443"],
            fileURL: directory.appendingPathComponent("absent", isDirectory: false),
            fileAttributes: { try realAttributesForTest($0) })
        let resolved = try resolver.resolve()
        XCTAssertEqual(resolved.absoluteString, "https://heed.example:8443")
    }

    func testUrlWithCredentialsRejected() throws {
        let resolver = ServiceURLResolver(
            environment: ["HEED_SERVICE_URL": "http://user:pass@example.com"],
            fileURL: directory.appendingPathComponent("absent", isDirectory: false),
            fileAttributes: { try realAttributesForTest($0) })
        XCTAssertThrowsError(try resolver.resolve()) { error in
            XCTAssertEqual(
                error as? ServiceURLError,
                .invalid(value: "http://user:pass@example.com"))
        }
    }
}
