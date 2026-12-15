import Foundation

/// Fetches read-only timeline data from the Heed service.
public protocol TimelineFetching: Sendable {
    /// Calls `GET /week` for the current week's rollup and configured display zone.
    func week() async throws -> WeekRollup

    /// Calls `GET /entries?day=<yyyy-MM-dd>` for check-in entries on that service-zone day.
    func entries(day: TimelineDay) async throws -> [TimelineEntry]

    /// Calls `GET /events?day=<yyyy-MM-dd>` for presence transitions on that service-zone day.
    func events(day: TimelineDay) async throws -> [TimelinePresenceEvent]
}

/// Calls `GET /week`, `GET /entries?day=`, and `GET /events?day=` over HTTP
/// with the shared API key.
public struct HttpTimelineFetcher: TimelineFetching {
    private let transport: ServiceTransport

    /// Creates a fetcher. `session` is injectable for tests.
    public init(baseURL: URL,
                apiKeyProvider: any ApiKeyProviding,
                session: URLSession = .shared) {
        transport = ServiceTransport(
            baseURL: baseURL, apiKeyProvider: apiKeyProvider, session: session)
    }

    public func week() async throws -> WeekRollup {
        let data = try await transport.perform(method: "GET", path: "week")
        return try decode(WeekRollup.self, from: data, label: "week rollup")
    }

    public func entries(day: TimelineDay) async throws -> [TimelineEntry] {
        let data = try await transport.perform(
            method: "GET",
            path: "entries",
            query: [URLQueryItem(name: "day", value: day.iso)])
        return try decode([TimelineEntry].self, from: data, label: "entries")
    }

    public func events(day: TimelineDay) async throws -> [TimelinePresenceEvent] {
        let data = try await transport.perform(
            method: "GET",
            path: "events",
            query: [URLQueryItem(name: "day", value: day.iso)])
        return try decode([TimelinePresenceEvent].self, from: data, label: "events")
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data, label: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw EventDeliveryError.transient(
                reason: "200 response body was not valid \(label): \(error.localizedDescription)")
        }
    }
}
