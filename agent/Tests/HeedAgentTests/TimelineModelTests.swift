import Foundation
import XCTest
@testable import HeedAgent

final class TimelineModelTests: XCTestCase {
    private let chicago = TimeZone(identifier: "America/Chicago")!
    private let utc = TimeZone(identifier: "UTC")!
    private let enUS = Locale(identifier: "en_US_POSIX")

    private func utcDate(_ iso: String) -> Date {
        HeedISO8601.lenientDate(from: iso)!
    }

    // MARK: - TimelineDay Validation & Calendar Math

    func testTimelineDayValidation() {
        XCTAssertNotNil(TimelineDay(iso: "2026-12-15"))
        XCTAssertNotNil(TimelineDay(iso: "2028-02-29")) // leap year
        XCTAssertNil(TimelineDay(iso: "2026-02-29"))    // non-leap year
        XCTAssertNil(TimelineDay(iso: "2026-04-31"))
        XCTAssertNil(TimelineDay(iso: "2026-13-01"))
        XCTAssertNil(TimelineDay(iso: "2026-00-10"))
        XCTAssertNil(TimelineDay(iso: "2026-1-5"))
        XCTAssertNil(TimelineDay(iso: "not-a-date"))
        XCTAssertTrue(TimelineDay(iso: "2026-12-14")! < TimelineDay(iso: "2026-12-15")!)
    }

    func testMondayBucketingAndWeekDays() throws {
        let sunday = try XCTUnwrap(TimelineDay(iso: "2026-12-13"))
        XCTAssertEqual(sunday.mondayOfWeek.iso, "2026-12-07")

        let monday = try XCTUnwrap(TimelineDay(iso: "2026-12-07"))
        XCTAssertEqual(monday.mondayOfWeek.iso, "2026-12-07")

        let wednesday = try XCTUnwrap(TimelineDay(iso: "2026-12-09"))
        XCTAssertEqual(wednesday.mondayOfWeek.iso, "2026-12-07")

        let days = sunday.weekDays
        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days.map(\.iso), [
            "2026-12-07",
            "2026-12-08",
            "2026-12-09",
            "2026-12-10",
            "2026-12-11",
            "2026-12-12",
            "2026-12-13",
        ])
    }

    func testAddingDaysAcrossMonthYearAndLeapDay() throws {
        let feb28Leap = try XCTUnwrap(TimelineDay(iso: "2028-02-28"))
        XCTAssertEqual(feb28Leap.adding(days: 1).iso, "2028-02-29")
        XCTAssertEqual(feb28Leap.adding(days: 2).iso, "2028-03-01")

        let feb28Common = try XCTUnwrap(TimelineDay(iso: "2026-02-28"))
        XCTAssertEqual(feb28Common.adding(days: 1).iso, "2026-03-01")

        let yearEnd = try XCTUnwrap(TimelineDay(iso: "2026-12-31"))
        XCTAssertEqual(yearEnd.adding(days: 1).iso, "2027-01-01")
        XCTAssertEqual(yearEnd.adding(days: 1).adding(days: -1).iso, "2026-12-31")
    }

    func testTodayInZoneRespectsZoneBoundary() {
        let instant = utcDate("2026-12-16T04:30:00Z")
        XCTAssertEqual(TimelineDay.today(in: chicago, now: instant).iso, "2026-12-15")
        XCTAssertEqual(TimelineDay.today(in: utc, now: instant).iso, "2026-12-16")
    }

    func testDstBoundsInChicago() throws {
        let springForward = try XCTUnwrap(TimelineDay(iso: "2026-03-08"))
        let springBounds = springForward.bounds(in: chicago)
        XCTAssertEqual(springBounds.start, utcDate("2026-03-08T06:00:00Z"))
        XCTAssertEqual(springBounds.end, utcDate("2026-03-09T05:00:00Z"))
        XCTAssertEqual(springBounds.end.timeIntervalSince(springBounds.start), 23 * 3600, accuracy: 0.001)

        let fallBack = try XCTUnwrap(TimelineDay(iso: "2026-11-01"))
        let fallBounds = fallBack.bounds(in: chicago)
        XCTAssertEqual(fallBounds.start, utcDate("2026-11-01T05:00:00Z"))
        XCTAssertEqual(fallBounds.end, utcDate("2026-11-02T06:00:00Z"))
        XCTAssertEqual(fallBounds.end.timeIntervalSince(fallBounds.start), 25 * 3600, accuracy: 0.001)
    }

    func testDateAndTimeFormattingPinnedToZone() throws {
        let day = try XCTUnwrap(TimelineDay(iso: "2026-12-15"))
        XCTAssertEqual(day.shortWeekdayLabel(in: chicago, locale: enUS), "Tue")
        XCTAssertEqual(day.weekdayDateLabel(in: chicago, locale: enUS), "Tue, Dec 15")
        XCTAssertEqual(day.weekRangeLabel(in: chicago, locale: enUS), "Dec 14 \u{2013} Dec 20, 2026")

        let crossYear = try XCTUnwrap(TimelineDay(iso: "2026-12-30"))
        XCTAssertEqual(crossYear.weekRangeLabel(in: chicago, locale: enUS), "Dec 28, 2026 \u{2013} Jan 3, 2027")

        let instant = utcDate("2026-12-15T15:05:00Z")
        let normalizeSpaces: (String) -> String = {
            $0.replacingOccurrences(of: "\u{202F}", with: " ")
              .replacingOccurrences(of: "\u{00A0}", with: " ")
        }
        XCTAssertEqual(normalizeSpaces(TimelineFormatting.formatTime(instant, in: chicago, locale: enUS)), "9:05 AM")
        XCTAssertEqual(normalizeSpaces(TimelineFormatting.formatTime(instant, in: utc, locale: enUS)), "3:05 PM")

        XCTAssertEqual(TimelineFormatting.formatMinutes(-10), "0m")
        XCTAssertEqual(TimelineFormatting.formatMinutes(0), "0m")
        XCTAssertEqual(TimelineFormatting.formatMinutes(45), "45m")
        XCTAssertEqual(TimelineFormatting.formatMinutes(60), "1h")
        XCTAssertEqual(TimelineFormatting.formatMinutes(90), "1h 30m")
    }

    // MARK: - PresenceBand Derivation

    func testPresenceBandClippingMergingAndFiltering() throws {
        let day = try XCTUnwrap(TimelineDay(iso: "2026-12-15"))
        // Chicago CST bounds: 2026-12-15T06:00:00Z .. 2026-12-16T06:00:00Z
        let bounds = day.bounds(in: chicago)

        let entries: [TimelineEntry] = [
            // Crosses start-of-day boundary -> clipped to [06:00Z, 06:30Z] (30m)
            TimelineEntry(
                id: "edge-start",
                timestamp: utcDate("2026-12-15T06:30:00Z"),
                windowStart: utcDate("2026-12-15T05:00:00Z"),
                windowEnd: utcDate("2026-12-15T06:30:00Z")),
            // Overlapping pair + adjacent third -> single band [14:00Z, 16:00Z] (120m)
            TimelineEntry(
                id: "overlap-2",
                timestamp: utcDate("2026-12-15T15:30:00Z"),
                windowStart: utcDate("2026-12-15T14:30:00Z"),
                windowEnd: utcDate("2026-12-15T15:30:00Z")),
            TimelineEntry(
                id: "overlap-1",
                timestamp: utcDate("2026-12-15T15:00:00Z"),
                windowStart: utcDate("2026-12-15T14:00:00Z"),
                windowEnd: utcDate("2026-12-15T15:00:00Z")),
            TimelineEntry(
                id: "adjacent",
                timestamp: utcDate("2026-12-15T16:00:00Z"),
                windowStart: utcDate("2026-12-15T15:30:00Z"),
                windowEnd: utcDate("2026-12-15T16:00:00Z")),
            // Crosses end-of-day boundary -> clipped to [05:30Z next day, 06:00Z next day] (30m)
            TimelineEntry(
                id: "edge-end",
                timestamp: utcDate("2026-12-16T05:55:00Z"),
                windowStart: utcDate("2026-12-16T05:30:00Z"),
                windowEnd: utcDate("2026-12-16T07:00:00Z")),
            // Ignored: missing windowStart
            TimelineEntry(
                id: "missing-start",
                timestamp: utcDate("2026-12-15T18:00:00Z"),
                windowStart: nil,
                windowEnd: utcDate("2026-12-15T18:00:00Z")),
            // Ignored: missing windowEnd
            TimelineEntry(
                id: "missing-end",
                timestamp: utcDate("2026-12-15T18:00:00Z"),
                windowStart: utcDate("2026-12-15T17:00:00Z"),
                windowEnd: nil),
            // Ignored: inverted window
            TimelineEntry(
                id: "inverted",
                timestamp: utcDate("2026-12-15T19:00:00Z"),
                windowStart: utcDate("2026-12-15T19:30:00Z"),
                windowEnd: utcDate("2026-12-15T19:00:00Z")),
            // Ignored: entirely before day
            TimelineEntry(
                id: "before-day",
                timestamp: utcDate("2026-12-15T05:00:00Z"),
                windowStart: utcDate("2026-12-15T04:00:00Z"),
                windowEnd: utcDate("2026-12-15T05:00:00Z")),
            // Ignored: ends right at dayStart from prior day
            TimelineEntry(
                id: "ends-at-midnight",
                timestamp: utcDate("2026-12-15T06:00:00Z"),
                windowStart: utcDate("2026-12-15T05:30:00Z"),
                windowEnd: utcDate("2026-12-15T06:00:00Z")),
            // Ignored: entirely after day
            TimelineEntry(
                id: "after-day",
                timestamp: utcDate("2026-12-16T07:00:00Z"),
                windowStart: utcDate("2026-12-16T06:00:00Z"),
                windowEnd: utcDate("2026-12-16T07:00:00Z")),
        ]

        let bands = PresenceBand.derive(from: entries, day: day, in: chicago)
        XCTAssertEqual(bands, [
            PresenceBand(start: bounds.start, end: utcDate("2026-12-15T06:30:00Z"), minutes: 30),
            PresenceBand(start: utcDate("2026-12-15T14:00:00Z"), end: utcDate("2026-12-15T16:00:00Z"), minutes: 120),
            PresenceBand(start: utcDate("2026-12-16T05:30:00Z"), end: bounds.end, minutes: 30),
        ])
    }

    // MARK: - Merged Ordering & Week Summary

    func testMergedTimelineOrderingAndTieBreaks() {
        let t1 = utcDate("2026-12-15T15:00:00Z")
        let t2 = utcDate("2026-12-15T16:00:00Z")

        let entries = [
            TimelineEntry(id: "entry-b", timestamp: t1),
            TimelineEntry(id: "entry-a", timestamp: t1),
            TimelineEntry(id: "entry-late", timestamp: t2),
        ]
        let events = [
            TimelinePresenceEvent(id: "ev-b", type: .idle, timestamp: t1),
            TimelinePresenceEvent(id: "ev-a", type: .active, timestamp: t1),
        ]

        let merged = TimelineItem.merged(entries: entries, events: events)
        XCTAssertEqual(merged.map(\.id), ["ev-a", "ev-b", "entry-a", "entry-b", "entry-late"])
    }

    func testWeekDaySummaryAggregation() throws {
        let day = try XCTUnwrap(TimelineDay(iso: "2026-12-15"))
        let t1 = utcDate("2026-12-15T15:00:00Z")
        let t2 = utcDate("2026-12-15T17:30:00Z")

        let entries = [
            TimelineEntry(
                id: "e2",
                timestamp: t2,
                splits: [
                    TimelineSplit(subTaskId: "SP-1", minutes: 30),
                    TimelineSplit(subTaskId: "SP-2", minutes: 15),
                ]),
            TimelineEntry(
                id: "e1",
                timestamp: t1,
                splits: [TimelineSplit(subTaskId: "SP-1", minutes: 45)]),
        ]
        let events = [
            TimelinePresenceEvent(id: "ev1", type: .active, timestamp: t1),
            TimelinePresenceEvent(id: "ev2", type: .idle, timestamp: t2),
            TimelinePresenceEvent(id: "ev3", type: .woke, timestamp: t2),
        ]

        let summary = WeekDaySummary.summarize(day: day, entries: entries, events: events)
        XCTAssertEqual(summary.day, day)
        XCTAssertEqual(summary.entryCount, 2)
        XCTAssertEqual(summary.splitMinutes, 90)
        XCTAssertEqual(summary.firstCheckIn, t1)
        XCTAssertEqual(summary.lastCheckIn, t2)
        XCTAssertEqual(summary.eventCount, 3)

        let empty = WeekDaySummary.summarize(day: day, entries: [], events: [])
        XCTAssertEqual(empty.entryCount, 0)
        XCTAssertEqual(empty.splitMinutes, 0)
        XCTAssertNil(empty.firstCheckIn)
        XCTAssertNil(empty.lastCheckIn)
        XCTAssertEqual(empty.eventCount, 0)
    }

    // MARK: - Wire JSON Decoding

    func testDecodesTimelineEntryWireShapes() throws {
        let json = """
        [
          {
            "id": "entry-1",
            "timestamp": "2026-12-15T15:30:00.250Z",
            "notes": "Updated HAProxy",
            "windowStart": "2026-12-15T14:45:00Z",
            "windowEnd": "2026-12-15T15:30:00.250Z",
            "zone": "America/Chicago",
            "splits": [{"subTaskId": "SP-12", "minutes": 45}],
            "correctsId": "prior-1",
            "parsed": false
          },
          {
            "id": "entry-minimal",
            "timestamp": "2026-12-15T16:00:00Z",
            "notes": null,
            "windowStart": null,
            "windowEnd": null,
            "correctsId": null
          }
        ]
        """
        let decoded = try JSONDecoder().decode([TimelineEntry].self, from: Data(json.utf8))
        XCTAssertEqual(decoded.count, 2)

        let first = decoded[0]
        XCTAssertEqual(first.id, "entry-1")
        XCTAssertEqual(first.timestamp, utcDate("2026-12-15T15:30:00.250Z"))
        XCTAssertEqual(first.notes, "Updated HAProxy")
        XCTAssertEqual(first.windowStart, utcDate("2026-12-15T14:45:00Z"))
        XCTAssertEqual(first.windowEnd, utcDate("2026-12-15T15:30:00.250Z"))
        XCTAssertEqual(first.zone, "America/Chicago")
        XCTAssertEqual(first.splits, [TimelineSplit(subTaskId: "SP-12", minutes: 45)])
        XCTAssertEqual(first.correctsId, "prior-1")
        XCTAssertFalse(first.parsed)

        let second = decoded[1]
        XCTAssertEqual(second.id, "entry-minimal")
        XCTAssertEqual(second.notes, "")
        XCTAssertNil(second.windowStart)
        XCTAssertNil(second.windowEnd)
        XCTAssertNil(second.zone)
        XCTAssertEqual(second.splits, [])
        XCTAssertNil(second.correctsId)
        XCTAssertTrue(second.parsed)
    }

    func testDecodesPresenceEventsIncludingUnknownType() throws {
        let json = """
        [
          {
            "id": "ev-1",
            "type": "active",
            "timestamp": "2026-12-15T15:00:00.500Z",
            "zone": "America/Chicago"
          },
          {
            "id": "ev-future",
            "type": "away-custom",
            "timestamp": "2026-12-15T15:10:00Z"
          }
        ]
        """
        let decoded = try JSONDecoder().decode([TimelinePresenceEvent].self, from: Data(json.utf8))
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].eventType, .active)
        XCTAssertEqual(decoded[0].zone, "America/Chicago")
        XCTAssertEqual(decoded[1].type, "away-custom")
        XCTAssertNil(decoded[1].eventType)
        XCTAssertNil(decoded[1].zone)
    }

    func testDecodesWeekRollupWithDisplayZoneAndDefaults() throws {
        let full = """
        {
          "weekStart": "2026-12-07",
          "weekEnd": "2026-12-13",
          "subTasks": [
            {"subTaskId": "SP-12", "subTaskTitle": "Lab 1 migration", "recordedMinutes": 60}
          ],
          "unplannedMinutes": 15,
          "displayZone": "America/Chicago"
        }
        """
        let rollup = try JSONDecoder().decode(WeekRollup.self, from: Data(full.utf8))
        XCTAssertEqual(rollup.weekStart, "2026-12-07")
        XCTAssertEqual(rollup.weekEnd, "2026-12-13")
        XCTAssertEqual(rollup.displayZone, "America/Chicago")
        XCTAssertEqual(rollup.subTasks, [
            WeekSubTaskTime(subTaskId: "SP-12", subTaskTitle: "Lab 1 migration", recordedMinutes: 60),
        ])
        XCTAssertEqual(rollup.unplannedMinutes, 15)
        XCTAssertEqual(rollup.totalMinutes, 75)

        let minimal = try JSONDecoder().decode(WeekRollup.self, from: Data("{}".utf8))
        XCTAssertEqual(minimal.weekStart, "")
        XCTAssertEqual(minimal.weekEnd, "")
        XCTAssertNil(minimal.displayZone)
        XCTAssertEqual(minimal.subTasks, [])
        XCTAssertEqual(minimal.unplannedMinutes, 0)
    }
}

final class HttpTimelineFetcherTests: XCTestCase {
    private var session: URLSession!
    private let baseURL = URL(string: "http://heed.test")!

    override func setUp() {
        StubURLProtocol.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() {
        session.invalidateAndCancel()
        StubURLProtocol.reset()
    }

    private func makeFetcher(key: String? = "test-key") -> HttpTimelineFetcher {
        HttpTimelineFetcher(
            baseURL: baseURL,
            apiKeyProvider: StubApiKeyProvider(key: key),
            session: session)
    }

    func testWeekSendsGetWithApiKeyAndDecodesDisplayZone() async throws {
        let body = """
        {
          "weekStart": "2026-12-07",
          "weekEnd": "2026-12-13",
          "subTasks": [],
          "unplannedMinutes": 10,
          "displayZone": "America/Chicago"
        }
        """
        StubURLProtocol.canned = .init(statusCode: 200, body: Data(body.utf8))

        let rollup = try await makeFetcher().week()
        XCTAssertEqual(rollup.displayZone, "America/Chicago")
        XCTAssertEqual(rollup.unplannedMinutes, 10)

        let request = try XCTUnwrap(StubURLProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "http://heed.test/week")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Heed-Api-Key"), "test-key")
    }

    func testEntriesSendsDayQueryAndApiKey() async throws {
        let body = """
        [{"id":"e1","timestamp":"2026-12-15T15:00:00Z","notes":"Worked"}]
        """
        StubURLProtocol.canned = .init(statusCode: 200, body: Data(body.utf8))
        let day = try XCTUnwrap(TimelineDay(iso: "2026-12-15"))

        let entries = try await makeFetcher().entries(day: day)
        XCTAssertEqual(entries.map(\.id), ["e1"])

        let request = try XCTUnwrap(StubURLProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "http://heed.test/entries?day=2026-12-15")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Heed-Api-Key"), "test-key")
    }

    func testEventsSendsDayQueryAndApiKey() async throws {
        let body = """
        [{"id":"ev1","type":"active","timestamp":"2026-12-15T14:00:00Z","zone":"America/Chicago"}]
        """
        StubURLProtocol.canned = .init(statusCode: 200, body: Data(body.utf8))
        let day = try XCTUnwrap(TimelineDay(iso: "2026-12-15"))

        let events = try await makeFetcher().events(day: day)
        XCTAssertEqual(events.map(\.id), ["ev1"])
        XCTAssertEqual(events.first?.eventType, .active)

        let request = try XCTUnwrap(StubURLProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.absoluteString, "http://heed.test/events?day=2026-12-15")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Heed-Api-Key"), "test-key")
    }

    func testClassifiesDecodeAndHttpFailures() async throws {
        let day = try XCTUnwrap(TimelineDay(iso: "2026-12-15"))
        for (status, body) in [(401, ""), (500, ""), (200, "not-json")] {
            StubURLProtocol.canned = .init(statusCode: status, body: Data(body.utf8))
            do {
                _ = try await makeFetcher().entries(day: day)
                XCTFail("expected failure for status \(status)")
            } catch EventDeliveryError.unauthorized {
                XCTAssertEqual(status, 401)
            } catch EventDeliveryError.transient {
                XCTAssertNotEqual(status, 401)
            } catch {
                XCTFail("unexpected error: \(error)")
            }
        }
    }
}
