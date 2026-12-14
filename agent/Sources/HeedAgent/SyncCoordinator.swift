import Foundation
import os

/// Told by the state poller whether the service answered.
public protocol SyncReporting: Sendable {
    /// `GET /state` succeeded: the service is reachable again. Applies the
    /// configured retention, flushes the offline queue, and returns true when
    /// anything was delivered (the caller should then refresh `/state`).
    func stateReachable(config: AgentConfig) async -> Bool

    /// `GET /state` failed with `error` (`EventDeliveryError` or
    /// `ApiKeyError`).
    func stateFailed(_ error: any Error) async
}

/// Sends events, entries, and replies to the service while it is reachable
/// and queues them locally when it is not (FR-12), then flushes the queue on
/// reconnect in the contract's order: events, entries, replies, each in
/// original order (FR-13 retention applies). It also owns the sync state the
/// menu-bar warning shows.
///
/// Failure handling follows HTTP-CONTRACT.md: 401 stops synchronization and
/// warns; 400 is permanent so the item is dropped (events/replies/entries
/// already queued) or reported to the caller (live answers); 5xx, network,
/// and timeout failures are transient, so data stays queued and is retried.
/// An unreadable Keychain key also keeps data queued and warns.
public actor SyncCoordinator: EventSending, PromptAnswering, SyncReporting, OfflineStateReading {
    private let queue: OfflineQueue
    private let eventSender: any EventSending
    private let delivery: any QueueDelivering
    private let status: any SyncStatusReceiving
    private let now: @Sendable () -> Date
    private let zone: @Sendable () -> String
    private let logger = Logger(subsystem: HeedDefaults.logSubsystem, category: "sync")

    private var retentionSeconds: Double
    private var state: SyncState = .online
    private var flushing = false
    private var published: SyncStatus?

    /// Creates a coordinator. `retentionSeconds` is the cached (or default)
    /// retention until the first successful `/state` supplies a newer one.
    /// The clock and zone are injectable for tests.
    public init(queue: OfflineQueue,
                eventSender: any EventSending,
                delivery: any QueueDelivering,
                status: any SyncStatusReceiving,
                retentionSeconds: Double = AgentConfig.defaults.offlineQueueRetentionSeconds,
                now: @escaping @Sendable () -> Date = { Date() },
                zone: @escaping @Sendable () -> String = { TimeZone.current.identifier }) {
        self.queue = queue
        self.eventSender = eventSender
        self.delivery = delivery
        self.status = status
        self.retentionSeconds = retentionSeconds
        self.now = now
        self.zone = zone
    }

    /// Publishes the starting status (including anything left in the queue
    /// from a previous run) so the menu bar is accurate from launch.
    public func start() async {
        await expire()
        await publish()
    }

    public func isOffline() -> Bool { state != .online }

    // MARK: - Submitting

    /// Sends presence events live when online with nothing queued ahead of
    /// them; otherwise queues them. Always returns nil: the caller does not
    /// need the per-item result. A 400 drops the batch (retrying cannot
    /// help). Throws `OfflineQueueError` when the events could be neither
    /// sent nor saved.
    public func send(events: [PresenceEvent]) async throws -> EventsResult? {
        await expire()
        if await canSendLive() {
            do {
                _ = try await eventSender.send(events: events)
                return nil
            } catch EventDeliveryError.permanent(let statusCode, _) {
                logger.error("presence events rejected (HTTP \(statusCode, privacy: .public)); dropped")
                return nil
            } catch {
                record(failure: error)
            }
        }
        try await queue.append(events: events)
        await publish()
        return nil
    }

    /// Sends an answer live when online with nothing queued ahead of it;
    /// otherwise (or on a transient/401/key failure) queues it, which counts
    /// as answered. Throws `EventDeliveryError.permanent` when the service
    /// rejects the payload (the prompt stays pending), or `OfflineQueueError`
    /// when the answer could be neither sent nor saved.
    public func send(_ answer: PromptAnswer, for prompt: PendingPrompt, at date: Date) async throws {
        await expire()
        let answerRecord = answer.record(id: prompt.id, at: date, zone: zone())
        if await canSendLive() {
            do {
                switch answerRecord {
                case .entry(let entry): try await delivery.deliver(entry: entry)
                case .reply(let reply): try await delivery.deliver(reply: reply)
                }
                return
            } catch {
                if case EventDeliveryError.permanent = error { throw error }
                record(failure: error)
            }
        }
        switch answerRecord {
        case .entry(let entry): try await queue.append(entry: entry)
        case .reply(let reply): try await queue.append(reply: reply)
        }
        await publish()
    }

    // MARK: - Reporting from the poller

    public func stateReachable(config: AgentConfig) async -> Bool {
        retentionSeconds = config.offlineQueueRetentionSeconds
        state = .online
        let delivered = await flush()
        await publish()
        return delivered > 0
    }

    public func stateFailed(_ error: any Error) async {
        record(failure: error)
        await publish()
    }

    // MARK: - Internals

    /// Live sends are allowed only while online, not mid-flush, and with an
    /// empty queue, so nothing overtakes older queued items.
    private func canSendLive() async -> Bool {
        guard state == .online, !flushing else { return false }
        return await queue.contents.isEmpty
    }

    /// Classifies a failed attempt into the sync state. Permanent (400)
    /// failures are handled by callers and never reach here.
    private func record(failure error: any Error) {
        switch error {
        case EventDeliveryError.unauthorized:
            state = .unauthorized
            logger.warning("API key rejected (401); sync stopped")
        case is ApiKeyError:
            state = .apiKeyUnavailable
            logger.warning("API key unavailable; sync paused")
        case EventDeliveryError.transient(let reason):
            state = .unreachable(reason: reason)
            logger.error("service unreachable: \(reason, privacy: .public)")
        default:
            state = .unreachable(reason: error.localizedDescription)
            logger.error("sync failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Drops queued items older than the retention window. A queue write
    /// failure is logged; the next attempt retries.
    private func expire() async {
        do {
            try await queue.purgeExpired(now: now(), retentionSeconds: retentionSeconds)
        } catch {
            logger.error("queue purge failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func publish() async {
        let next = SyncStatus(state: state, queuedCount: await queue.contents.count)
        guard next != published else { return }
        published = next
        await status.update(next)
    }

    /// Delivers the whole queue — events, then entries, then replies — and
    /// returns how many items left the queue. Stops at the first transient
    /// failure so order is preserved; the rest waits for the next attempt.
    private func flush() async -> Int {
        guard !flushing else { return 0 }
        flushing = true
        defer { flushing = false }
        await expire()
        let pending = await queue.contents
        var removed = 0

        if !pending.events.isEmpty {
            let outcome = await flushEvents(pending.events)
            removed += outcome.removed
            guard outcome.completed else { return removed }
        }
        for entry in pending.entries {
            guard await deliverQueued(id: entry.id, kind: "entry", {
                try await self.delivery.deliver(entry: entry)
            }, remove: { try await self.queue.remove(entryIDs: [entry.id]) }) else { return removed }
            removed += 1
        }
        for reply in pending.replies {
            guard await deliverQueued(id: reply.id, kind: "reply", {
                try await self.delivery.deliver(reply: reply)
            }, remove: { try await self.queue.remove(replyIDs: [reply.id]) }) else { return removed }
            removed += 1
        }
        return removed
    }

    /// Sends queued events as one batch. On a whole-batch 400, falls back to
    /// one request per event so a single bad event cannot block the rest.
    private func flushEvents(_ events: [PresenceEvent]) async -> (removed: Int, completed: Bool) {
        do {
            let result = try await eventSender.send(events: events)
            for rejected in result?.rejected ?? [] {
                logger.error("queued event rejected and dropped: \(rejected.reason, privacy: .public)")
            }
            return await removeEvents(events)
        } catch EventDeliveryError.permanent {
            var removed = 0
            for event in events {
                let delivered = await deliverQueued(id: event.id, kind: "event", {
                    _ = try await self.eventSender.send(events: [event])
                }, remove: { try await self.queue.remove(eventIDs: [event.id]) })
                guard delivered else { return (removed, false) }
                removed += 1
            }
            return (removed, true)
        } catch {
            record(failure: error)
            return (0, false)
        }
    }

    private func removeEvents(_ events: [PresenceEvent]) async -> (removed: Int, completed: Bool) {
        do {
            try await queue.remove(eventIDs: Set(events.map(\.id)))
            return (events.count, true)
        } catch {
            logger.error("queue not updated after delivery: \(error.localizedDescription, privacy: .public)")
            return (0, false)
        }
    }

    /// Delivers one queued item and removes it. A 400 drops the item (it can
    /// never succeed). Returns false to stop the flush: on a transient/401/
    /// key failure (recorded in the sync state) or when the queue cannot be
    /// updated (the item will be re-sent and the service dedups by id).
    private func deliverQueued(id: String,
                               kind: String,
                               _ send: () async throws -> Void,
                               remove: () async throws -> Void) async -> Bool {
        do {
            try await send()
        } catch EventDeliveryError.permanent(let statusCode, _) {
            logger.error("queued \(kind, privacy: .public) \(id, privacy: .public) rejected (HTTP \(statusCode, privacy: .public)); dropped")
        } catch {
            record(failure: error)
            return false
        }
        do {
            try await remove()
            return true
        } catch {
            logger.error("queue not updated after delivery: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
