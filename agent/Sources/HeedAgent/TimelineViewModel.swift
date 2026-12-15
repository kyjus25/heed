import Combine
import Foundation
import os

/// Granularity shown in the native timeline window.
public enum TimelineMode: String, Sendable, Equatable, CaseIterable {
    case day
    case week
}

/// Loading lifecycle for the native timeline window.
public enum TimelinePhase: Sendable, Equatable {
    case loading
    case loaded
    case failed(String)
}

/// State and data orchestration for the read-only native timeline window.
///
/// Resolves the Heed service's configured display zone from `GET /week` before
/// issuing any `?day=` query, and performs all calendar math, navigation,
/// presence-band derivation, and formatting in that zone. Never falls back to
/// the device-local time zone or calendar.
@MainActor
public final class TimelineViewModel: ObservableObject {
    /// Active view granularity (day or week).
    @Published public private(set) var mode: TimelineMode = .day

    /// Selected calendar day in the service's display zone, or `nil` until the
    /// service display zone has been resolved.
    @Published public private(set) var anchor: TimelineDay?

    /// Service display zone resolved from `GET /week`, or `nil` until resolved.
    @Published public private(set) var displayZone: TimeZone?

    /// Current loading phase.
    @Published public private(set) var phase: TimelinePhase = .loading

    /// Check-in entries loaded for `anchor` when in `.day` mode.
    @Published public private(set) var dayEntries: [TimelineEntry] = []

    /// Presence transitions loaded for `anchor` when in `.day` mode.
    @Published public private(set) var dayEvents: [TimelinePresenceEvent] = []

    /// Monday–Sunday day summaries loaded when in `.week` mode.
    @Published public private(set) var weekSummaries: [WeekDaySummary] = []

    /// Current-week rollup from `GET /week` when in `.week` mode for the
    /// current week, or `nil` otherwise.
    @Published public private(set) var rollup: WeekRollup?

    /// True when `anchor`'s Monday–Sunday week contains today in `displayZone`.
    @Published public private(set) var isCurrentWeek: Bool = false

    private let fetcher: any TimelineFetching
    private let now: @Sendable () -> Date
    private let logger = Logger(subsystem: HeedDefaults.logSubsystem, category: "timeline")
    private var loadSequence: UInt64 = 0
    private var activeTask: Task<Void, Never>?

    /// Creates a view model backed by `fetcher`. `now` is injectable for tests.
    public init(fetcher: any TimelineFetching,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.fetcher = fetcher
        self.now = now
    }

    // MARK: - Loading

    /// Resolves the service display zone (if not yet cached) and loads data for
    /// the current `mode` and `anchor`.
    ///
    /// Fails closed on any fetch or zone-resolution error by clearing loaded
    /// data and transitioning `phase` to `.failed`.
    public func load() async {
        loadSequence &+= 1
        let seq = loadSequence
        phase = .loading
        clearLoadedData()

        do {
            let zone: TimeZone
            var resolvedRollupFromZoneFetch: WeekRollup?
            if let cachedZone = displayZone {
                zone = cachedZone
            } else {
                let initialRollup = try await fetcher.week()
                guard seq == loadSequence else { return }
                guard let rawZone = initialRollup.displayZone?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawZone.isEmpty else {
                    fail(with: "The Heed service did not report a display zone.", seq: seq)
                    return
                }
                let normalized = rawZone == "Z" ? "UTC" : rawZone
                guard let parsedZone = TimeZone(identifier: normalized) else {
                    fail(with: "The Heed service reported an unrecognized display zone (\(rawZone)).", seq: seq)
                    return
                }
                displayZone = parsedZone
                zone = parsedZone
                resolvedRollupFromZoneFetch = initialRollup
            }

            let todayInZone = TimelineDay.today(in: zone, now: now())
            let activeAnchor: TimelineDay
            if let existing = anchor {
                activeAnchor = existing
            } else {
                anchor = todayInZone
                activeAnchor = todayInZone
            }

            let currentWeek = activeAnchor.mondayOfWeek == todayInZone.mondayOfWeek

            switch mode {
            case .day:
                async let entriesTask = fetcher.entries(day: activeAnchor)
                async let eventsTask = fetcher.events(day: activeAnchor)
                let (entries, events) = try await (entriesTask, eventsTask)
                guard seq == loadSequence else { return }
                dayEntries = entries
                dayEvents = events
                weekSummaries = []
                rollup = nil
                isCurrentWeek = currentWeek
                phase = .loaded

            case .week:
                let days = activeAnchor.weekDays
                let fetcher = self.fetcher
                let reusedRollup = resolvedRollupFromZoneFetch
                async let summariesTask = Self.fetchWeekSummaries(days: days, fetcher: fetcher)
                async let rollupTask: WeekRollup? = {
                    guard currentWeek else { return nil }
                    if let reusedRollup { return reusedRollup }
                    return try await fetcher.week()
                }()
                let (summaries, fetchedRollup) = try await (summariesTask, rollupTask)
                guard seq == loadSequence else { return }
                dayEntries = []
                dayEvents = []
                weekSummaries = summaries
                rollup = fetchedRollup
                isCurrentWeek = currentWeek
                phase = .loaded
            }
        } catch {
            guard seq == loadSequence else { return }
            let message = Self.errorMessage(for: error)
            logger.error("timeline load failed: \(error.localizedDescription, privacy: .public)")
            fail(with: message, seq: seq)
        }
    }

    /// Retries loading the current view.
    @discardableResult
    public func retry() -> Task<Void, Never> {
        startLoad()
    }

    // MARK: - Navigation

    /// Navigates backward by 1 day (in `.day` mode) or 7 days (in `.week` mode).
    /// No-op until the display zone and anchor have been resolved.
    @discardableResult
    public func previous() -> Task<Void, Never>? {
        guard let current = anchor else { return nil }
        anchor = current.adding(days: mode == .day ? -1 : -7)
        return startLoad()
    }

    /// Navigates forward by 1 day (in `.day` mode) or 7 days (in `.week` mode).
    /// No-op until the display zone and anchor have been resolved.
    @discardableResult
    public func next() -> Task<Void, Never>? {
        guard let current = anchor else { return nil }
        anchor = current.adding(days: mode == .day ? 1 : 7)
        return startLoad()
    }

    /// Jumps to today in the service's configured display zone.
    /// No-op until the display zone has been resolved.
    @discardableResult
    public func today() -> Task<Void, Never>? {
        guard let zone = displayZone else { return nil }
        anchor = TimelineDay.today(in: zone, now: now())
        return startLoad()
    }

    /// Switches between `.day` and `.week` while keeping the current `anchor`.
    /// Triggers a load when the anchor has already been resolved.
    @discardableResult
    public func setMode(_ newMode: TimelineMode) -> Task<Void, Never>? {
        guard mode != newMode else { return nil }
        mode = newMode
        guard anchor != nil else { return nil }
        return startLoad()
    }

    /// Switches to `.day` mode anchored at `day` and loads that day.
    @discardableResult
    public func select(day: TimelineDay) -> Task<Void, Never> {
        mode = .day
        anchor = day
        return startLoad()
    }

    // MARK: - Derived View Helpers

    /// Presence bands derived for `anchor` in `displayZone`.
    public var dayBands: [PresenceBand] {
        guard let anchor, let displayZone else { return [] }
        return PresenceBand.derive(from: dayEntries, day: anchor, in: displayZone)
    }

    /// Total minutes covered across `dayBands`.
    public var totalBandMinutes: Int {
        dayBands.reduce(0) { $0 + $1.minutes }
    }

    /// Chronologically merged presence events and check-in entries for the active day.
    public var mergedDayItems: [TimelineItem] {
        TimelineItem.merged(entries: dayEntries, events: dayEvents)
    }

    /// Sum of split minutes across `dayEntries`.
    public var totalDaySplitMinutes: Int {
        dayEntries.reduce(0) { acc, entry in
            acc + entry.splits.reduce(0) { $0 + $1.minutes }
        }
    }

    /// Total check-in count across `weekSummaries`.
    public var totalWeekCheckIns: Int {
        weekSummaries.reduce(0) { $0 + $1.entryCount }
    }

    /// Total split minutes across `weekSummaries`.
    public var totalWeekSplitMinutes: Int {
        weekSummaries.reduce(0) { $0 + $1.splitMinutes }
    }

    /// Total recorded minutes in the active `rollup`, or `0` when absent.
    public var totalRollupMinutes: Int {
        rollup?.totalMinutes ?? 0
    }

    /// Today's calendar day in `displayZone`, or `nil` before zone resolution.
    public var todayDay: TimelineDay? {
        displayZone.map { TimelineDay.today(in: $0, now: now()) }
    }

    /// Human-readable header label for the active period in `displayZone`.
    public var periodLabel: String {
        periodLabel(locale: nil)
    }

    /// Human-readable header label for the active period in `displayZone` using
    /// an optional locale override (useful for deterministic tests).
    public func periodLabel(locale: Locale?) -> String {
        guard let anchor, let displayZone else { return "" }
        switch mode {
        case .day:
            return anchor.headerLabel(in: displayZone, locale: locale)
        case .week:
            return anchor.weekRangeLabel(in: displayZone, locale: locale)
        }
    }

    // MARK: - Private Helpers

    private func startLoad() -> Task<Void, Never> {
        activeTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.load()
        }
        activeTask = task
        return task
    }

    private func clearLoadedData() {
        dayEntries = []
        dayEvents = []
        weekSummaries = []
        rollup = nil
        isCurrentWeek = false
    }

    private func fail(with message: String, seq: UInt64) {
        guard seq == loadSequence else { return }
        clearLoadedData()
        phase = .failed(message)
    }

    private static func fetchWeekSummaries(
        days: [TimelineDay],
        fetcher: any TimelineFetching
    ) async throws -> [WeekDaySummary] {
        let indexed: [(Int, WeekDaySummary)] = try await withThrowingTaskGroup(
            of: (Int, WeekDaySummary).self
        ) { group in
            for (index, day) in days.enumerated() {
                group.addTask {
                    async let entriesTask = fetcher.entries(day: day)
                    async let eventsTask = fetcher.events(day: day)
                    let (entries, events) = try await (entriesTask, eventsTask)
                    let summary = WeekDaySummary.summarize(
                        day: day,
                        entries: entries,
                        events: events)
                    return (index, summary)
                }
            }
            var collected: [(Int, WeekDaySummary)] = []
            collected.reserveCapacity(days.count)
            for try await pair in group {
                collected.append(pair)
            }
            return collected
        }
        return indexed.sorted { $0.0 < $1.0 }.map(\.1)
    }

    private static func errorMessage(for error: any Error) -> String {
        switch error {
        case EventDeliveryError.unauthorized:
            return "The Heed service rejected the API key."
        case is ApiKeyError:
            return "The API key could not be read."
        case EventDeliveryError.permanent(let statusCode, _):
            return "The Heed service rejected the request (HTTP \(statusCode))."
        case EventDeliveryError.transient:
            return "The Heed service is unreachable; try again."
        default:
            return "The Heed service is unreachable; try again."
        }
    }
}
