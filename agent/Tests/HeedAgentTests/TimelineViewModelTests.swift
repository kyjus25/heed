import Foundation
import XCTest
@testable import HeedAgent

private actor FakeTimelineFetcher: TimelineFetching {
    var weekHandler: @Sendable () async throws -> WeekRollup
    var entriesHandler: @Sendable (TimelineDay) async throws -> [TimelineEntry]
    var eventsHandler: @Sendable (TimelineDay) async throws -> [TimelinePresenceEvent]

    private(set) var weekCalls = 0
    private(set) var entryDays: [TimelineDay] = []
    private(set) var eventDays: [TimelineDay] = []

    init(
        week: @escaping @Sendable () async throws -> WeekRollup = {
            WeekRollup(
                weekStart: "2026-12-14",
                weekEnd: "2026-12-20",
                displayZone: "America/Chicago",
                subTasks: [WeekSubTaskTime(subTaskId: "SP-1", subTaskTitle: "Timeline", recordedMinutes: 90)],
                unplannedMinutes: 15)
        },
        entries: @escaping @Sendable (TimelineDay) async throws -> [TimelineEntry] = { _ in [] },
        events: @escaping @Sendable (TimelineDay) async throws -> [TimelinePresenceEvent] = { _ in [] }
    ) {
        self.weekHandler = week
        self.entriesHandler = entries
        self.eventsHandler = events
    }

    func setWeekHandler(_ handler: @escaping @Sendable () async throws -> WeekRollup) {
        weekHandler = handler
    }

    func setEntriesHandler(_ handler: @escaping @Sendable (TimelineDay) async throws -> [TimelineEntry]) {
        entriesHandler = handler
    }

    func setEventsHandler(_ handler: @escaping @Sendable (TimelineDay) async throws -> [TimelinePresenceEvent]) {
        eventsHandler = handler
    }

    func resetCounts() {
        weekCalls = 0
        entryDays = []
        eventDays = []
    }

    func week() async throws -> WeekRollup {
        weekCalls += 1
        return try await weekHandler()
    }

    func entries(day: TimelineDay) async throws -> [TimelineEntry] {
        entryDays.append(day)
        return try await entriesHandler(day)
    }

    func events(day: TimelineDay) async throws -> [TimelinePresenceEvent] {
        eventDays.append(day)
        return try await eventsHandler(day)
    }
}

@MainActor
final class TimelineViewModelTests: XCTestCase {
    private func utcDate(_ iso: String) -> Date {
        HeedISO8601.lenientDate(from: iso)!
    }

    func testResolvesServiceZoneFromWeekBeforeDayQuery() async throws {
        // 2026-12-16T04:30:00Z is 2026-12-15 in America/Chicago (22:30 CST),
        // but 2026-12-16 in UTC. Service zone must win.
        let now = utcDate("2026-12-16T04:30:00Z")
        let sampleEntry = TimelineEntry(
            id: "e1",
            timestamp: utcDate("2026-12-15T16:00:00Z"),
            notes: "Checked in",
            windowStart: utcDate("2026-12-15T15:15:00Z"),
            windowEnd: utcDate("2026-12-15T16:00:00Z"),
            splits: [TimelineSplit(subTaskId: "SP-1", minutes: 45)])
        let sampleEvent = TimelinePresenceEvent(
            id: "ev1",
            type: .active,
            timestamp: utcDate("2026-12-15T15:15:00Z"))

        let fetcher = FakeTimelineFetcher(
            entries: { _ in [sampleEntry] },
            events: { _ in [sampleEvent] })

        let model = TimelineViewModel(fetcher: fetcher, now: { now })
        XCTAssertNil(model.anchor)
        XCTAssertNil(model.displayZone)

        await model.load()

        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.displayZone?.identifier, "America/Chicago")
        XCTAssertEqual(model.anchor?.iso, "2026-12-15")
        XCTAssertEqual(model.dayEntries, [sampleEntry])
        XCTAssertEqual(model.dayEvents, [sampleEvent])
        XCTAssertEqual(model.dayBands.count, 1)
        XCTAssertEqual(model.totalBandMinutes, 45)
        XCTAssertEqual(model.totalDaySplitMinutes, 45)
        XCTAssertEqual(model.mergedDayItems.map(\.id), ["ev1", "e1"])

        let weekCalls = await fetcher.weekCalls
        let entryDays = await fetcher.entryDays
        let eventDays = await fetcher.eventDays
        XCTAssertEqual(weekCalls, 1)
        XCTAssertEqual(entryDays.map(\.iso), ["2026-12-15"])
        XCTAssertEqual(eventDays.map(\.iso), ["2026-12-15"])
    }

    func testMissingOrInvalidDisplayZoneFailsWithoutFetchingDayData() async {
        let now = utcDate("2026-12-15T18:00:00Z")
        let missingFetcher = FakeTimelineFetcher(week: {
            WeekRollup(weekStart: "2026-12-14", weekEnd: "2026-12-20", displayZone: nil)
        })
        let missingModel = TimelineViewModel(fetcher: missingFetcher, now: { now })

        await missingModel.load()

        guard case .failed(let message) = missingModel.phase else {
            return XCTFail("expected .failed phase, got \(missingModel.phase)")
        }
        XCTAssertTrue(message.localizedCaseInsensitiveContains("display zone"))
        XCTAssertNil(missingModel.displayZone)
        XCTAssertNil(missingModel.anchor)
        let missingEntryDays = await missingFetcher.entryDays
        let missingEventDays = await missingFetcher.eventDays
        XCTAssertTrue(missingEntryDays.isEmpty)
        XCTAssertTrue(missingEventDays.isEmpty)

        let invalidFetcher = FakeTimelineFetcher(week: {
            WeekRollup(weekStart: "2026-12-14", weekEnd: "2026-12-20", displayZone: "Mars/Olympus_Mons")
        })
        let invalidModel = TimelineViewModel(fetcher: invalidFetcher, now: { now })

        await invalidModel.load()

        guard case .failed(let invalidMsg) = invalidModel.phase else {
            return XCTFail("expected .failed phase for invalid zone, got \(invalidModel.phase)")
        }
        XCTAssertTrue(invalidMsg.localizedCaseInsensitiveContains("display zone"))
        let invalidEntryDays = await invalidFetcher.entryDays
        XCTAssertTrue(invalidEntryDays.isEmpty)
    }

    func testNavigationBeforeZoneResolvedIsNoOp() async {
        let now = utcDate("2026-12-15T18:00:00Z")
        let fetcher = FakeTimelineFetcher()
        let model = TimelineViewModel(fetcher: fetcher, now: { now })

        XCTAssertNil(model.previous())
        XCTAssertNil(model.next())
        XCTAssertNil(model.today())
        XCTAssertNil(model.anchor)
        let weekCalls = await fetcher.weekCalls
        XCTAssertEqual(weekCalls, 0)
    }

    func testDayNavigationAndModeSwitchPreserveAnchor() async {
        let now = utcDate("2026-12-15T18:00:00Z") // Tuesday in America/Chicago
        let fetcher = FakeTimelineFetcher()
        let model = TimelineViewModel(fetcher: fetcher, now: { now })

        await model.load()
        XCTAssertEqual(model.anchor?.iso, "2026-12-15")
        await fetcher.resetCounts()

        await model.previous()?.value
        XCTAssertEqual(model.anchor?.iso, "2026-12-14")
        let afterPrevWeekCalls = await fetcher.weekCalls
        XCTAssertEqual(afterPrevWeekCalls, 0) // displayZone is cached

        await model.next()?.value
        await model.next()?.value
        XCTAssertEqual(model.anchor?.iso, "2026-12-16")

        await model.today()?.value
        XCTAssertEqual(model.anchor?.iso, "2026-12-15")

        // Switch to week mode: keeps anchor, loads 7 days + current-week rollup.
        await model.setMode(.week)?.value
        XCTAssertEqual(model.mode, .week)
        XCTAssertEqual(model.anchor?.iso, "2026-12-15")
        XCTAssertEqual(model.weekSummaries.map(\.day.iso), [
            "2026-12-14", "2026-12-15", "2026-12-16", "2026-12-17",
            "2026-12-18", "2026-12-19", "2026-12-20",
        ])
        XCTAssertTrue(model.isCurrentWeek)
        XCTAssertEqual(model.rollup?.totalMinutes, 105)
        XCTAssertEqual(model.totalRollupMinutes, 105)

        // Previous in week mode shifts by 7 days; rollup is nil for non-current week.
        await fetcher.resetCounts()
        await model.previous()?.value
        XCTAssertEqual(model.anchor?.iso, "2026-12-08")
        XCTAssertFalse(model.isCurrentWeek)
        XCTAssertNil(model.rollup)
        let priorWeekRollupCalls = await fetcher.weekCalls
        XCTAssertEqual(priorWeekRollupCalls, 0)

        // Select a day from week view switches back to day mode at that day.
        let picked = TimelineDay(iso: "2026-12-10")!
        await model.select(day: picked).value
        XCTAssertEqual(model.mode, .day)
        XCTAssertEqual(model.anchor, picked)
        let lastEntryDays = await fetcher.entryDays
        XCTAssertEqual(lastEntryDays.last, picked)
    }

    func testWeekModeAggregatesSummariesInMondayOrder() async {
        let now = utcDate("2026-12-15T18:00:00Z")
        let tMon = utcDate("2026-12-14T15:00:00Z")
        let tWed1 = utcDate("2026-12-16T15:00:00Z")
        let tWed2 = utcDate("2026-12-16T18:00:00Z")

        let fetcher = FakeTimelineFetcher(
            entries: { day in
                switch day.iso {
                case "2026-12-14":
                    return [TimelineEntry(
                        id: "m1",
                        timestamp: tMon,
                        splits: [TimelineSplit(subTaskId: "SP-1", minutes: 30)])]
                case "2026-12-16":
                    return [
                        TimelineEntry(
                            id: "w1",
                            timestamp: tWed1,
                            splits: [TimelineSplit(subTaskId: "SP-1", minutes: 45)]),
                        TimelineEntry(
                            id: "w2",
                            timestamp: tWed2,
                            splits: [TimelineSplit(subTaskId: "SP-2", minutes: 15)]),
                    ]
                default:
                    return []
                }
            },
            events: { day in
                day.iso == "2026-12-14"
                    ? [TimelinePresenceEvent(id: "ev-m", type: .active, timestamp: tMon)]
                    : []
            })

        let model = TimelineViewModel(fetcher: fetcher, now: { now })
        _ = model.setMode(.week)
        await model.load()

        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.weekSummaries.count, 7)
        XCTAssertEqual(model.weekSummaries[0].day.iso, "2026-12-14")
        XCTAssertEqual(model.weekSummaries[0].entryCount, 1)
        XCTAssertEqual(model.weekSummaries[0].splitMinutes, 30)
        XCTAssertEqual(model.weekSummaries[0].eventCount, 1)
        XCTAssertEqual(model.weekSummaries[2].day.iso, "2026-12-16")
        XCTAssertEqual(model.weekSummaries[2].entryCount, 2)
        XCTAssertEqual(model.weekSummaries[2].splitMinutes, 60)
        XCTAssertEqual(model.weekSummaries[2].firstCheckIn, tWed1)
        XCTAssertEqual(model.weekSummaries[2].lastCheckIn, tWed2)
        XCTAssertEqual(model.totalWeekCheckIns, 3)
        XCTAssertEqual(model.totalWeekSplitMinutes, 90)
        // Initial zone-resolution /week fetch was reused for current-week rollup.
        let weekCalls = await fetcher.weekCalls
        XCTAssertEqual(weekCalls, 1)
    }

    func testFetchFailureClearsStaleDataAndMapsErrors() async {
        let now = utcDate("2026-12-15T18:00:00Z")
        let entry = TimelineEntry(id: "e1", timestamp: utcDate("2026-12-15T15:00:00Z"))
        let event = TimelinePresenceEvent(id: "ev1", type: .active, timestamp: utcDate("2026-12-15T15:00:00Z"))

        let fetcher = FakeTimelineFetcher(
            entries: { _ in [entry] },
            events: { _ in [event] })
        let model = TimelineViewModel(fetcher: fetcher, now: { now })

        await model.load()
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertEqual(model.dayEntries.count, 1)
        XCTAssertEqual(model.dayEvents.count, 1)

        // Unauthorized clears prior loaded data and reports API key rejected.
        await fetcher.setEntriesHandler { _ in throw EventDeliveryError.unauthorized }
        await model.retry().value
        XCTAssertTrue(model.dayEntries.isEmpty)
        XCTAssertTrue(model.dayEvents.isEmpty)
        XCTAssertTrue(model.weekSummaries.isEmpty)
        XCTAssertNil(model.rollup)
        guard case .failed(let unauthMessage) = model.phase else {
            return XCTFail("expected .failed on unauthorized")
        }
        XCTAssertTrue(unauthMessage.localizedCaseInsensitiveContains("API key"))

        // ApiKeyError reports key could not be read.
        await fetcher.setEntriesHandler { _ in throw ApiKeyError.keyMalformed }
        await model.load()
        guard case .failed(let keyMessage) = model.phase else {
            return XCTFail("expected .failed on ApiKeyError")
        }
        XCTAssertTrue(keyMessage.localizedCaseInsensitiveContains("API key"))

        // Transient failure reports service unreachable.
        await fetcher.setEntriesHandler { _ in throw EventDeliveryError.transient(reason: "HTTP 503") }
        await model.load()
        guard case .failed(let transientMessage) = model.phase else {
            return XCTFail("expected .failed on transient error")
        }
        XCTAssertTrue(transientMessage.localizedCaseInsensitiveContains("unreachable"))
    }
}
