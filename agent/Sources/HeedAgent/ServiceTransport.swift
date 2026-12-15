import Foundation
import os

/// Shared request plumbing for the agent's JSON calls: API-key header,
/// explicit timeout, and the contract's status classification (401 stops
/// syncing, 400 is permanent, everything else is transient).
struct ServiceTransport: Sendable {
    let baseURL: URL
    let apiKeyProvider: any ApiKeyProviding
    let session: URLSession

    private static let logger = Logger(subsystem: "org.dempsay.heed.agent", category: "transport")

    /// Performs one request and returns the `200` body. Throws
    /// `EventDeliveryError` for any other outcome, or `ApiKeyError` when the
    /// key cannot be read.
    func perform(method: String,
                 path: String,
                 query: [URLQueryItem] = [],
                 headers: [String: String] = [:],
                 body: Data? = nil) async throws -> Data {
        let endpoint = baseURL.appendingPathComponent(path)
        let url: URL
        if query.isEmpty {
            url = endpoint
        } else if var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) {
            components.queryItems = (components.queryItems ?? []) + query
            url = components.url ?? endpoint
        } else {
            url = endpoint
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(try apiKeyProvider.apiKey(), forHTTPHeaderField: "X-Heed-Api-Key")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        request.timeoutInterval = 10

        Self.logger.info("\(method, privacy: .public) \(url.absoluteString, privacy: .public)")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            Self.logger.error("transport failure for \(url.absoluteString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw EventDeliveryError.transient(reason: "transport failure: \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            throw EventDeliveryError.transient(reason: "response was not HTTP")
        }
        Self.logger.info("\(method, privacy: .public) \(url.absoluteString, privacy: .public) -> HTTP \(http.statusCode, privacy: .public)")
        switch http.statusCode {
        case 200:
            return data
        case 401:
            throw EventDeliveryError.unauthorized
        case 400:
            throw EventDeliveryError.permanent(
                statusCode: http.statusCode, body: String(decoding: data, as: UTF8.self))
        default:
            throw EventDeliveryError.transient(reason: "HTTP \(http.statusCode)")
        }
    }
}
