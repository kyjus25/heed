import Foundation
import os

/// The agent's current backend configuration (cached, backend, or built-in
/// defaults). `StatePoller` is the production source.
public protocol ConfigProviding: Sendable {
    /// The configuration currently in force.
    var config: AgentConfig { get async }
}

extension StatePoller: ConfigProviding {}

/// Whether the service is currently unreachable or failing.
public protocol OfflineStateReading: Sendable {
    /// True while synchronization is not succeeding.
    func isOffline() async -> Bool
}

/// The local prompt timer used while the service is unreachable (FR-12).
/// It counts *active* time — presence active, input recent, inside the
/// cached working hours — since the last check-in, and when the cached
/// cadence (45 minutes by default) is reached it prompts with the canned
/// text. Active time accrues whether or not the service is up so the timer
/// is already warm when connectivity drops; it only prompts while offline,
/// because online the service decides.
public actor OfflinePromptScheduler {
    /// What one tick decided.
    public enum Outcome: Sendable, Equatable {
        /// The service is reachable; the service owns prompting.
        case online
        /// Offline, but idle/locked or outside working hours: no time accrues.
        case inactive
        /// Offline and active, not yet at the cadence.
        case waiting(remainingSeconds: Double)
        /// A snooze or meeting reply is holding prompts back.
        case suppressed(until: Date)
        /// A canned prompt became pending.
        case prompted
        /// A prompt was due but one is already pending.
        case alreadyPending
    }

    private let presence: any PresenceReading
    private let idle: any IdleTimeProviding
    private let configProvider: any ConfigProviding
    private let offline: any OfflineStateReading
    private let sink: any PromptReceiving
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Double) async throws -> Void
    private let tickIntervalSeconds: Double

    private var lastTick: Date?
    private var activeSeconds: Double = 0
    private var suppressedUntil: Date?

    /// Creates a scheduler. The clock and sleeper are injectable for tests.
    /// A single tick never credits more than twice `tickIntervalSeconds`, so
    /// time asleep is not counted as active time.
    public init(presence: any PresenceReading,
                idle: any IdleTimeProviding,
                config: any ConfigProviding,
                offline: any OfflineStateReading,
                sink: any PromptReceiving,
                tickIntervalSeconds: Double = HeedDefaults.tickIntervalSeconds,
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Double) async throws -> Void = {
                    try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000))
                }) {
        self.presence = presence
        self.idle = idle
        self.configProvider = config
        self.offline = offline
        self.sink = sink
        self.tickIntervalSeconds = tickIntervalSeconds
        self.now = now
        self.sleep = sleep
    }

    /// Active seconds accrued since the last check-in.
    public var accruedActiveSeconds: Double { activeSeconds }

    /// Records an accepted answer: a check-in restarts the cadence; a snooze
    /// or meeting reply holds prompts back for its duration (these replies
    /// are queued while offline, so the service cannot enforce them).
    public func noteAnswer(_ answer: PromptAnswer, at date: Date) {
        switch answer {
        case .checkIn:
            activeSeconds = 0
            suppressedUntil = nil
        case .snooze15:
            suppressedUntil = date.addingTimeInterval(15 * 60)
        case .inMeeting(let minutes):
            suppressedUntil = date.addingTimeInterval(Double(minutes) * 60)
        }
    }

    /// Advances the timer by the time since the last tick and prompts when
    /// due. Call every `tickIntervalSeconds`.
    public func tick() async -> Outcome {
        let current = now()
        let elapsed = lastTick.map {
            min(max(current.timeIntervalSince($0), 0), tickIntervalSeconds * 2)
        } ?? 0
        lastTick = current

        let config = await configProvider.config
        let isActive = await presence.presenceState() == .active
            && idle.idleSeconds() < config.idleThresholdSeconds
            && WorkingHours.contains(current, in: config)
        if isActive { activeSeconds += elapsed }

        guard await offline.isOffline() else { return .online }
        guard isActive else { return .inactive }
        guard activeSeconds >= config.promptCadenceSeconds else {
            return .waiting(remainingSeconds: config.promptCadenceSeconds - activeSeconds)
        }
        if let until = suppressedUntil, current < until { return .suppressed(until: until) }

        let prompt = PendingPrompt(
            text: HeedDefaults.cannedPrompt, policy: .ask, receivedAt: current)
        return await sink.receive(prompt) ? .prompted : .alreadyPending
    }

    /// Ticks until cancelled.
    public func run() async {
        while !Task.isCancelled {
            _ = await tick()
            do {
                try await sleep(tickIntervalSeconds)
            } catch {
                // Cancelled while sleeping: shutdown, leave the loop.
                return
            }
        }
    }
}
