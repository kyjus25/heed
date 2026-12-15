import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import HeedAgent

private actor FakeUITimelineFetcher: TimelineFetching {
    var weekResult: WeekRollup
    var entriesByDay: [String: [TimelineEntry]]
    var eventsByDay: [String: [TimelinePresenceEvent]]
    private(set) var weekCalls = 0
    private(set) var entriesCalls = 0
    private(set) var eventsCalls = 0

    init(
        weekResult: WeekRollup = WeekRollup(
            weekStart: "2026-12-14",
            weekEnd: "2026-12-20",
            displayZone: "America/Chicago",
            subTasks: [
                WeekSubTaskTime(subTaskId: "SP-12", subTaskTitle: "Swift timeline UI", recordedMinutes: 135),
            ],
            unplannedMinutes: 20),
        entriesByDay: [String: [TimelineEntry]] = [:],
        eventsByDay: [String: [TimelinePresenceEvent]] = [:]
    ) {
        self.weekResult = weekResult
        self.entriesByDay = entriesByDay
        self.eventsByDay = eventsByDay
    }

    func week() async throws -> WeekRollup {
        weekCalls += 1
        return weekResult
    }

    func entries(day: TimelineDay) async throws -> [TimelineEntry] {
        entriesCalls += 1
        return entriesByDay[day.iso] ?? []
    }

    func events(day: TimelineDay) async throws -> [TimelinePresenceEvent] {
        eventsCalls += 1
        return eventsByDay[day.iso] ?? []
    }
}

@MainActor
final class TimelineUITests: XCTestCase {
    private func utcDate(_ iso: String) -> Date {
        HeedISO8601.lenientDate(from: iso)!
    }

    private func normalizeSpaces(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    func testBandFractionsRespectServiceZoneAndDstBounds() {
        let chicago = TimeZone(identifier: "America/Chicago")!
        // Standard 24-hour winter day (UTC-6): 2026-12-15 00:00 CST = 06:00Z, 24:00 CST = next day 06:00Z.
        let standardDay = TimelineDay(iso: "2026-12-15")!
        let standardBand = PresenceBand(
            start: utcDate("2026-12-15T12:00:00Z"), // 6:00 AM CST -> 0.25
            end: utcDate("2026-12-15T18:00:00Z"))   // 12:00 PM CST -> 0.50
        let standardFractions = TimelineView.bandFractions(
            bands: [standardBand],
            day: standardDay,
            in: chicago)
        XCTAssertEqual(standardFractions.count, 1)
        XCTAssertEqual(standardFractions[0].start, 0.25, accuracy: 0.0001)
        XCTAssertEqual(standardFractions[0].end, 0.50, accuracy: 0.0001)

        // Spring-forward 23-hour day in America/Chicago: 2026-03-08.
        // 00:00 CST = 06:00Z, 06:00 CDT = 11:00Z (5 elapsed hours out of 23).
        let springDay = TimelineDay(iso: "2026-03-08")!
        let springBand = PresenceBand(
            start: utcDate("2026-03-08T11:00:00Z"),
            end: utcDate("2026-03-08T17:00:00Z")) // 11 elapsed hours out of 23
        let springFractions = TimelineView.bandFractions(
            bands: [springBand],
            day: springDay,
            in: chicago)
        XCTAssertEqual(springFractions[0].start, 5.0 / 23.0, accuracy: 0.0001)
        XCTAssertEqual(springFractions[0].end, 11.0 / 23.0, accuracy: 0.0001)
    }

    func testHourTickLabelsAndCheckInRangeUseServiceZone() {
        let chicago = TimeZone(identifier: "America/Chicago")!
        let locale = Locale(identifier: "en_US_POSIX")
        let day = TimelineDay(iso: "2026-12-15")!

        let ticks = TimelineView.hourTickLabels(for: day, in: chicago, locale: locale).map(normalizeSpaces)
        XCTAssertEqual(ticks, ["12:00 AM", "6:00 AM", "12:00 PM", "6:00 PM", "12:00 AM"])

        let emptySummary = WeekDaySummary(day: day, entryCount: 0, splitMinutes: 0, eventCount: 0)
        XCTAssertEqual(TimelineView.checkInRangeText(for: emptySummary, in: chicago, locale: locale), "-")

        let singleTime = utcDate("2026-12-15T15:30:00Z") // 9:30 AM CST
        let singleSummary = WeekDaySummary(
            day: day,
            entryCount: 1,
            splitMinutes: 30,
            firstCheckIn: singleTime,
            lastCheckIn: singleTime,
            eventCount: 1)
        XCTAssertEqual(
            normalizeSpaces(TimelineView.checkInRangeText(for: singleSummary, in: chicago, locale: locale)),
            "9:30 AM")

        let laterTime = utcDate("2026-12-15T22:15:00Z") // 4:15 PM CST
        let rangeSummary = WeekDaySummary(
            day: day,
            entryCount: 2,
            splitMinutes: 90,
            firstCheckIn: singleTime,
            lastCheckIn: laterTime,
            eventCount: 3)
        XCTAssertEqual(
            normalizeSpaces(TimelineView.checkInRangeText(for: rangeSummary, in: chicago, locale: locale)),
            "9:30 AM - 4:15 PM")
    }

    func testPresenceLabelsAndBandTrackAccessibilitySummary() {
        let t = utcDate("2026-12-15T15:00:00Z")
        XCTAssertEqual(TimelineView.presenceLabel(for: TimelinePresenceEvent(id: "1", type: .active, timestamp: t)), "Active")
        XCTAssertEqual(TimelineView.presenceLabel(for: TimelinePresenceEvent(id: "2", type: .idle, timestamp: t)), "Idle")
        XCTAssertEqual(TimelineView.presenceLabel(for: TimelinePresenceEvent(id: "3", type: .locked, timestamp: t)), "Locked")
        XCTAssertEqual(TimelineView.presenceLabel(for: TimelinePresenceEvent(id: "4", type: .woke, timestamp: t)), "Woke")
        XCTAssertEqual(TimelineView.presenceLabel(for: TimelinePresenceEvent(id: "5", type: "paused", timestamp: t)), "Paused")
        XCTAssertEqual(TimelineView.presenceLabel(for: TimelinePresenceEvent(id: "6", type: "   ", timestamp: t)), "Event")

        let chicago = TimeZone(identifier: "America/Chicago")!
        let locale = Locale(identifier: "en_US_POSIX")
        let band = PresenceBand(
            start: utcDate("2026-12-15T15:00:00Z"),
            end: utcDate("2026-12-15T16:30:00Z"))
        let summary = TimelineView.bandTrackAccessibilitySummary(
            bands: [band],
            totalMinutes: band.minutes,
            in: chicago,
            locale: locale)
        XCTAssertEqual(normalizeSpaces(summary), "1 presence band, 1h 30m covered: 9:00 AM to 10:30 AM")
    }

    func testTimelineWindowControllerCreatesReusesAndReloadsOnReopen() async {
        let now = utcDate("2026-12-15T18:00:00Z")
        let fetcher = FakeUITimelineFetcher(
            entriesByDay: [
                "2026-12-15": [
                    TimelineEntry(
                        id: "e1",
                        timestamp: utcDate("2026-12-15T16:00:00Z"),
                        notes: "Built native timeline view",
                        windowStart: utcDate("2026-12-15T15:15:00Z"),
                        windowEnd: utcDate("2026-12-15T16:00:00Z"),
                        splits: [TimelineSplit(subTaskId: "SP-12", minutes: 45)]),
                ],
            ],
            eventsByDay: [
                "2026-12-15": [
                    TimelinePresenceEvent(
                        id: "ev1",
                        type: .active,
                        timestamp: utcDate("2026-12-15T15:15:00Z")),
                ],
            ])
        let viewModel = TimelineViewModel(fetcher: fetcher, now: { now })
        let controller = TimelineWindowController(viewModel: viewModel)

        // No window created and no fetches triggered before show().
        XCTAssertNil(controller.window)
        let initialWeekCalls = await fetcher.weekCalls
        XCTAssertEqual(initialWeekCalls, 0)

        // First show() creates the reusable window and loads data.
        controller.show()
        await controller.lastLoadTask?.value

        guard let firstWindow = controller.window else {
            return XCTFail("expected NSWindow after show()")
        }
        XCTAssertEqual(firstWindow.title, "Heed Timeline")
        XCTAssertFalse(firstWindow.isReleasedWhenClosed)
        XCTAssertTrue(firstWindow.styleMask.contains(.resizable))
        XCTAssertEqual(viewModel.phase, .loaded)
        XCTAssertEqual(viewModel.displayZone?.identifier, "America/Chicago")

        let entriesAfterFirstShow = await fetcher.entriesCalls
        XCTAssertEqual(entriesAfterFirstShow, 1)

        // Closing hides the window; reopening reuses the same instance and reloads.
        firstWindow.close()
        controller.show()
        await controller.lastLoadTask?.value

        XCTAssertTrue(controller.window === firstWindow)
        let entriesAfterReopen = await fetcher.entriesCalls
        XCTAssertEqual(entriesAfterReopen, 2)

        firstWindow.close()
    }

    func testTimelineViewRendersPreloadedDayAndWeekStatesWithoutCrashing() async {
        let now = utcDate("2026-12-15T18:00:00Z")
        let fetcher = FakeUITimelineFetcher(
            entriesByDay: [
                "2026-12-15": [
                    TimelineEntry(
                        id: "e1",
                        timestamp: utcDate("2026-12-15T16:00:00Z"),
                        notes: "Worked on timeline UI",
                        windowStart: utcDate("2026-12-15T15:15:00Z"),
                        windowEnd: utcDate("2026-12-15T16:00:00Z"),
                        splits: [TimelineSplit(subTaskId: "SP-12", minutes: 45)],
                        correctsId: "e0",
                        parsed: false),
                ],
            ],
            eventsByDay: [
                "2026-12-15": [
                    TimelinePresenceEvent(
                        id: "ev1",
                        type: .active,
                        timestamp: utcDate("2026-12-15T15:15:00Z")),
                ],
            ])
        let viewModel = TimelineViewModel(fetcher: fetcher, now: { now })
        await viewModel.load()
        XCTAssertEqual(viewModel.phase, .loaded)

        let hostingView = NSHostingView(rootView: TimelineView(viewModel: viewModel))
        hostingView.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hostingView.fittingSize.width, 0)
        XCTAssertGreaterThan(hostingView.fittingSize.height, 0)

        // Switch to week mode and re-layout.
        await viewModel.setMode(.week)?.value
        XCTAssertEqual(viewModel.phase, .loaded)
        XCTAssertTrue(viewModel.isCurrentWeek)
        hostingView.layoutSubtreeIfNeeded()

        // Navigate to previous week (non-current week rollup note + Go to current week).
        await viewModel.previous()?.value
        XCTAssertFalse(viewModel.isCurrentWeek)
        XCTAssertNil(viewModel.rollup)
        hostingView.layoutSubtreeIfNeeded()
    }
}
