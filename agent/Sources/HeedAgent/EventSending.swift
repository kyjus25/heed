import Foundation
import os

/// Delivers presence event batches to the Heed service.
public protocol EventSending: Sendable {
    /// Sends one batch of events. Returns the service's per-item result, or
    /// nil when the service answered 200 without a result body. Throws
    /// `EventDeliveryError` describing why delivery failed.
    func send(events: [PresenceEvent]) async throws -> EventsResult?
}

/// Why a request could not be delivered, classified per HTTP-CONTRACT.md:
/// 401 must stop syncing, 400 is permanent, everything else is transient.
/// Also used by the state poller and the prompt answerer.
public enum EventDeliveryError: Error {
    /// The service rejected the API key (401); the agent must stop syncing.
    case unauthorized

    /// The batch was permanently rejected (400); retrying will not help.
    case permanent(statusCode: Int, body: String)

    /// A transient failure (5xx, network, timeout, or an unreadable
    /// response); the same batch may succeed later.
    case transient(reason: String)
}

/// Posts event batches to `POST /events` over HTTP with the shared API key.
public struct HttpEventSender: EventSending {
    private let baseURL: URL
    private let apiKeyProvider: any ApiKeyProviding
    private let session: URLSession

    private static let logger = Logger(subsystem: "org.dempsay.heed.agent", category: "transport")

    /// Creates a sender. `session` is injectable for tests.
    public init(baseURL: URL,
                apiKeyProvider: any ApiKeyProviding,
                session: URLSession = .shared) {
        self.baseURL = baseURL
        self.apiKeyProvider = apiKeyProvider
        self.session = session
    }

    public func send(events: [PresenceEvent]) async throws -> EventsResult? {
        let apiKey = try apiKeyProvider.apiKey()
        let url = baseURL.appendingPathComponent("events")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-Heed-Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10
        request.httpBody = try JSONEncoder().encode(events)

        Self.logger.info("POST \(url.absoluteString, privacy: .public) (\(events.count, privacy: .public) events)")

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
        Self.logger.info("POST \(url.absoluteString, privacy: .public) -> HTTP \(http.statusCode, privacy: .public)")
        switch http.statusCode {
        case 200:
            // The service may answer without a result body; that is still
            // a successful delivery.
            guard !data.isEmpty else { return nil }
            do {
                return try JSONDecoder().decode(EventsResult.self, from: data)
            } catch {
                throw EventDeliveryError.transient(
                    reason: "200 response body was not a valid result: \(error.localizedDescription)")
            }
        case 401:
            throw EventDeliveryError.unauthorized
        case 400:
            throw EventDeliveryError.permanent(
                statusCode: http.statusCode,
                body: String(decoding: data, as: UTF8.self))
        default:
            throw EventDeliveryError.transient(reason: "HTTP \(http.statusCode)")
        }
    }
}
