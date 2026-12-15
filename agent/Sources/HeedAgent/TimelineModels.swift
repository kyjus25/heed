import Foundation

/// One sub-task time split on a persisted check-in entry from `GET /entries?day=`.
public struct TimelineSplit: Decodable, Sendable, Equatable {
    public let subTaskId: String
    public let minutes: Int

    /// Creates a sub-task time split.
    public init(subTaskId: String, minutes: Int) {
        self.subTaskId = subTaskId
        self.minutes = minutes
    }
}

/// One persisted check-in entry decoded from `GET /entries?day=`.
public struct TimelineEntry: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let timestamp: Date
    public let notes: String
    public let windowStart: Date?
    public let windowEnd: Date?
    public let zone: String?
    public let splits: [TimelineSplit]
    public let correctsId: String?
    public let parsed: Bool

    /// Creates a timeline entry for tests and previews.
    public init(id: String,
                timestamp: Date,
                notes: String = "",
                windowStart: Date? = nil,
                windowEnd: Date? = nil,
                zone: String? = nil,
                splits: [TimelineSplit] = [],
                correctsId: String? = nil,
                parsed: Bool = true) {
        self.id = id
        self.timestamp = timestamp
        self.notes = notes
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.zone = zone
        self.splits = splits
        self.correctsId = correctsId
        self.parsed = parsed
    }

    private enum CodingKeys: String, CodingKey {
        case id, timestamp, notes, windowStart, windowEnd, zone, splits, correctsId, parsed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        timestamp = try HeedISO8601.decodeLenientUTC(container, key: .timestamp)
        notes = try container.decodeIfPresent(String.self, forKey: .notes) ?? ""
        windowStart = try HeedISO8601.decodeOptionalLenientUTC(container, key: .windowStart)
        windowEnd = try HeedISO8601.decodeOptionalLenientUTC(container, key: .windowEnd)
        zone = try container.decodeIfPresent(String.self, forKey: .zone)
        splits = try container.decodeIfPresent([TimelineSplit].self, forKey: .splits) ?? []
        correctsId = try container.decodeIfPresent(String.self, forKey: .correctsId)
        parsed = try container.decodeIfPresent(Bool.self, forKey: .parsed) ?? true
    }
}

/// One presence transition decoded from `GET /events?day=`.
///
/// The raw `type` string is preserved so an unknown future presence type never
/// fails decoding of an entire day's event stream; known types are exposed via
/// `eventType`.
public struct TimelinePresenceEvent: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let type: String
    public let timestamp: Date
    public let zone: String?

    /// Parsed presence event type when `type` matches one of the four contract
    /// values (`active`, `idle`, `locked`, `woke`), or `nil` for unknown values.
    public var eventType: PresenceEventType? {
        PresenceEventType(rawValue: type.lowercased())
    }

    /// Creates a timeline presence event with a raw wire type string.
    public init(id: String,
                type: String,
                timestamp: Date,
                zone: String? = nil) {
        self.id = id
        self.type = type
        self.timestamp = timestamp
        self.zone = zone
    }

    /// Creates a timeline presence event with a known `PresenceEventType`.
    public init(id: String,
                type: PresenceEventType,
                timestamp: Date,
                zone: String? = nil) {
        self.init(id: id, type: type.rawValue, timestamp: timestamp, zone: zone)
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, timestamp, zone
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        timestamp = try HeedISO8601.decodeLenientUTC(container, key: .timestamp)
        zone = try container.decodeIfPresent(String.self, forKey: .zone)
    }
}

/// Recorded time for one planned sub-task in a `GET /week` rollup.
public struct WeekSubTaskTime: Decodable, Sendable, Equatable, Identifiable {
    public let subTaskId: String
    public let subTaskTitle: String
    public let recordedMinutes: Int

    public var id: String { subTaskId }

    /// Creates a sub-task rollup row.
    public init(subTaskId: String, subTaskTitle: String, recordedMinutes: Int) {
        self.subTaskId = subTaskId
        self.subTaskTitle = subTaskTitle
        self.recordedMinutes = recordedMinutes
    }

    private enum CodingKeys: String, CodingKey {
        case subTaskId, subTaskTitle, recordedMinutes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        subTaskId = try container.decodeIfPresent(String.self, forKey: .subTaskId) ?? ""
        subTaskTitle = try container.decodeIfPresent(String.self, forKey: .subTaskTitle) ?? ""
        recordedMinutes = try container.decodeIfPresent(Int.self, forKey: .recordedMinutes) ?? 0
    }
}

/// Current-week rollup decoded from `GET /week`, including the service's
/// configured display zone.
public struct WeekRollup: Decodable, Sendable, Equatable {
    public let weekStart: String
    public let weekEnd: String
    public let displayZone: String?
    public let subTasks: [WeekSubTaskTime]
    public let unplannedMinutes: Int

    /// Total recorded minutes across planned sub-tasks plus unplanned time.
    public var totalMinutes: Int {
        subTasks.reduce(0) { $0 + $1.recordedMinutes } + unplannedMinutes
    }

    /// Creates a weekly rollup value for tests and previews.
    public init(weekStart: String,
                weekEnd: String,
                displayZone: String? = nil,
                subTasks: [WeekSubTaskTime] = [],
                unplannedMinutes: Int = 0) {
        self.weekStart = weekStart
        self.weekEnd = weekEnd
        self.displayZone = displayZone
        self.subTasks = subTasks
        self.unplannedMinutes = unplannedMinutes
    }

    private enum CodingKeys: String, CodingKey {
        case weekStart, weekEnd, displayZone, subTasks, unplannedMinutes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        weekStart = try container.decodeIfPresent(String.self, forKey: .weekStart) ?? ""
        weekEnd = try container.decodeIfPresent(String.self, forKey: .weekEnd) ?? ""
        displayZone = try container.decodeIfPresent(String.self, forKey: .displayZone)
        subTasks = try container.decodeIfPresent([WeekSubTaskTime].self, forKey: .subTasks) ?? []
        unplannedMinutes = try container.decodeIfPresent(Int.self, forKey: .unplannedMinutes) ?? 0
    }
}

/// A validated ISO-8601 calendar date (`yyyy-MM-dd`) interpreted in the Heed
/// service's configured display zone.
///
/// Date arithmetic (`adding(days:)`, `mondayOfWeek`, `weekDays`) uses a
/// Gregorian calendar pinned to UTC with a noon anchor so device-local time
/// zones and DST transitions can never shift calendar dates. Service-zone
/// instants (`today(in:now:)`, `bounds(in:)`, and label formatting) always
/// take an explicit `TimeZone`.
public struct TimelineDay: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// Canonical `yyyy-MM-dd` representation sent in `?day=` query parameters.
    public let iso: String

    /// Four-digit Gregorian calendar year.
    public let year: Int

    /// Gregorian month (`1...12`).
    public let month: Int

    /// Gregorian day of month (`1...31`).
    public let day: Int

    public var description: String { iso }

    private static let utcTimeZone = TimeZone(secondsFromGMT: 0)!

    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utcTimeZone
        return calendar
    }

    /// Parses and validates a strict `yyyy-MM-dd` calendar date.
    public init?(iso: String) {
        let bytes = Array(iso.utf8)
        guard bytes.count == 10,
              bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-") else {
            return nil
        }
        guard let year = Self.parseDigits(bytes[0..<4]),
              let month = Self.parseDigits(bytes[5..<7]),
              let day = Self.parseDigits(bytes[8..<10]),
              year >= 1,
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        let calendar = Self.utcCalendar
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = Self.utcTimeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        components.minute = 0
        components.second = 0
        guard let noon = calendar.date(from: components) else { return nil }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: noon)
        guard roundTrip.year == year, roundTrip.month == month, roundTrip.day == day else {
            return nil
        }
        self.year = year
        self.month = month
        self.day = day
        self.iso = iso
    }

    private init(validatedYear year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
        self.iso = Self.formatISO(year: year, month: month, day: day)
    }

    public static func < (lhs: TimelineDay, rhs: TimelineDay) -> Bool {
        lhs.iso < rhs.iso
    }

    /// Returns the calendar day containing `now` in the given service display zone.
    public static func today(in timeZone: TimeZone, now: Date = Date()) -> TimelineDay {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return TimelineDay(
            validatedYear: parts.year ?? 1970,
            month: parts.month ?? 1,
            day: parts.day ?? 1)
    }

    /// Shifts this date by `days` calendar days using UTC-noon math.
    public func adding(days: Int) -> TimelineDay {
        let calendar = Self.utcCalendar
        let shifted = calendar.date(byAdding: .day, value: days, to: utcNoon) ?? utcNoon
        let parts = calendar.dateComponents([.year, .month, .day], from: shifted)
        return TimelineDay(
            validatedYear: parts.year ?? year,
            month: parts.month ?? month,
            day: parts.day ?? day)
    }

    /// The Monday of the Monday–Sunday week containing this date.
    public var mondayOfWeek: TimelineDay {
        let weekday = Self.utcCalendar.component(.weekday, from: utcNoon)
        // Gregorian weekday: 1 = Sunday, 2 = Monday, ..., 7 = Saturday.
        let offset = weekday == 1 ? -6 : (2 - weekday)
        return adding(days: offset)
    }

    /// The seven consecutive days (Monday through Sunday) of this date's week.
    public var weekDays: [TimelineDay] {
        let monday = mondayOfWeek
        return (0..<7).map { monday.adding(days: $0) }
    }

    /// Half-open `[start, end)` service-zone midnight instants covering this day.
    ///
    /// Returns 23 hours on spring-forward days and 25 hours on fall-back days
    /// in DST-observing zones.
    public func bounds(in timeZone: TimeZone) -> (start: Date, end: Date) {
        let start = startOfDay(in: timeZone)
        let end = adding(days: 1).startOfDay(in: timeZone)
        return (start: start, end: end)
    }

    /// Full day header label in `timeZone` (for example `"Tuesday, Dec 15, 2026"`).
    public func headerLabel(in timeZone: TimeZone, locale: Locale? = nil) -> String {
        format(template: "EEEEMMMdyyyy", in: timeZone, locale: locale)
    }

    /// Short weekday and month/day label in `timeZone` (for example `"Tue, Dec 15"`).
    public func weekdayDateLabel(in timeZone: TimeZone, locale: Locale? = nil) -> String {
        format(template: "EEEMMMd", in: timeZone, locale: locale)
    }

    /// Short weekday label in `timeZone` (for example `"Tue"`).
    public func shortWeekdayLabel(in timeZone: TimeZone, locale: Locale? = nil) -> String {
        format(template: "EEE", in: timeZone, locale: locale)
    }

    /// Short month/day label in `timeZone` (for example `"Dec 15"` or `"Dec 15, 2026"`).
    public func shortDateLabel(in timeZone: TimeZone,
                               includeYear: Bool = false,
                               locale: Locale? = nil) -> String {
        format(template: includeYear ? "MMMdyyyy" : "MMMd", in: timeZone, locale: locale)
    }

    /// Monday–Sunday week range label in `timeZone` (for example
    /// `"Dec 7 – Dec 13, 2026"` or `"Dec 28, 2026 – Jan 3, 2027"`).
    public func weekRangeLabel(in timeZone: TimeZone, locale: Locale? = nil) -> String {
        let monday = mondayOfWeek
        let sunday = monday.adding(days: 6)
        let startText = monday.shortDateLabel(
            in: timeZone,
            includeYear: monday.year != sunday.year,
            locale: locale)
        let endText = sunday.shortDateLabel(
            in: timeZone,
            includeYear: true,
            locale: locale)
        return "\(startText) \u{2013} \(endText)"
    }

    private var utcNoon: Date {
        let calendar = Self.utcCalendar
        var components = DateComponents()
        components.calendar = calendar
        components.timeZone = Self.utcTimeZone
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        components.minute = 0
        components.second = 0
        return calendar.date(from: components)!
    }

    private func startOfDay(in timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 0
        components.minute = 0
        components.second = 0
        if let midnight = calendar.date(from: components) {
            return calendar.startOfDay(for: midnight)
        }
        // Midnight spring-forward gap fallback: anchor at noon and take startOfDay.
        components.hour = 12
        let noon = calendar.date(from: components) ?? utcNoon
        return calendar.startOfDay(for: noon)
    }

    private func format(template: String, in timeZone: TimeZone, locale: Locale?) -> String {
        let formatter = DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        if let locale {
            formatter.locale = locale
        }
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: bounds(in: timeZone).start)
    }

    private static func parseDigits(_ slice: ArraySlice<UInt8>) -> Int? {
        var result = 0
        for byte in slice {
            guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return nil }
            result = result * 10 + Int(byte - UInt8(ascii: "0"))
        }
        return result
    }

    private static func formatISO(year: Int, month: Int, day: Int) -> String {
        let y = pad(year, width: 4)
        let m = pad(month, width: 2)
        let d = pad(day, width: 2)
        return "\(y)-\(m)-\(d)"
    }

    private static func pad(_ value: Int, width: Int) -> String {
        let text = String(value)
        if text.count >= width { return text }
        return String(repeating: "0", count: width - text.count) + text
    }
}

/// One merged presence interval clipped to a day's bounds in the service display zone.
public struct PresenceBand: Sendable, Equatable, Identifiable {
    public let start: Date
    public let end: Date
    public let minutes: Int

    public var id: String {
        "\(start.timeIntervalSince1970)-\(end.timeIntervalSince1970)"
    }

    /// Creates a presence band with explicit bounds and rounded duration.
    public init(start: Date, end: Date, minutes: Int) {
        self.start = start
        self.end = end
        self.minutes = minutes
    }

    /// Creates a presence band, computing `minutes` as the rounded duration.
    public init(start: Date, end: Date) {
        let computed = max(0, Int((end.timeIntervalSince(start) / 60.0).rounded()))
        self.init(start: start, end: end, minutes: computed)
    }

    /// Derives sorted, clipped, merged presence bands for `day` in `timeZone`,
    /// mirroring `timeline.html`'s `buildPresenceBands`.
    ///
    /// Entries missing either window bound, with `windowEnd < windowStart`, or
    /// lying entirely outside the day's `[start, end)` bounds are ignored.
    /// Overlapping or adjacent bands (`start <= previous.end`) are merged.
    public static func derive(from entries: [TimelineEntry],
                              day: TimelineDay,
                              in timeZone: TimeZone) -> [PresenceBand] {
        let bounds = day.bounds(in: timeZone)
        var clipped: [(start: Date, end: Date)] = []

        for entry in entries {
            guard let windowStart = entry.windowStart,
                  let windowEnd = entry.windowEnd,
                  windowEnd >= windowStart else {
                continue
            }
            // Exclude windows entirely before the day (including those ending
            // right at dayStart from the previous day) or at/after dayEnd.
            if windowEnd < bounds.start
                || (windowEnd == bounds.start && windowStart < bounds.start)
                || windowStart >= bounds.end {
                continue
            }
            let start = max(windowStart, bounds.start)
            let end = min(windowEnd, bounds.end)
            guard end >= start else { continue }
            clipped.append((start: start, end: end))
        }

        clipped.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }

        var merged: [(start: Date, end: Date)] = []
        for band in clipped {
            if let last = merged.last, band.start <= last.end {
                if band.end > last.end {
                    merged[merged.count - 1].end = band.end
                }
            } else {
                merged.append(band)
            }
        }

        return merged.map { PresenceBand(start: $0.start, end: $0.end) }
    }
}

/// One chronological row in the merged day timeline: either a presence event
/// or a check-in entry.
public enum TimelineItem: Sendable, Equatable, Identifiable {
    case event(TimelinePresenceEvent)
    case entry(TimelineEntry)

    /// UTC instant used to order the item chronologically.
    public var timestamp: Date {
        switch self {
        case .event(let event): event.timestamp
        case .entry(let entry): entry.timestamp
        }
    }

    /// Underlying record identifier.
    public var id: String {
        switch self {
        case .event(let event): event.id
        case .entry(let entry): entry.id
        }
    }

    private var sortKindRank: Int {
        switch self {
        case .event: 0
        case .entry: 1
        }
    }

    /// Merges entries and presence events in ascending chronological order,
    /// breaking timestamp ties with presence events before check-in entries
    /// and then ascending `id` (mirroring the web timeline).
    public static func merged(entries: [TimelineEntry],
                              events: [TimelinePresenceEvent]) -> [TimelineItem] {
        let items = events.map(TimelineItem.event) + entries.map(TimelineItem.entry)
        return items.sorted { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            if lhs.sortKindRank != rhs.sortKindRank {
                return lhs.sortKindRank < rhs.sortKindRank
            }
            return lhs.id < rhs.id
        }
    }
}

/// Summary of one calendar day in the week view.
public struct WeekDaySummary: Sendable, Equatable, Identifiable {
    public let day: TimelineDay
    public let entryCount: Int
    public let splitMinutes: Int
    public let firstCheckIn: Date?
    public let lastCheckIn: Date?
    public let eventCount: Int

    public var id: String { day.iso }

    /// Creates a day summary.
    public init(day: TimelineDay,
                entryCount: Int,
                splitMinutes: Int,
                firstCheckIn: Date? = nil,
                lastCheckIn: Date? = nil,
                eventCount: Int) {
        self.day = day
        self.entryCount = entryCount
        self.splitMinutes = splitMinutes
        self.firstCheckIn = firstCheckIn
        self.lastCheckIn = lastCheckIn
        self.eventCount = eventCount
    }

    /// Aggregates a day's check-in entries and presence events into a summary row.
    public static func summarize(day: TimelineDay,
                                 entries: [TimelineEntry],
                                 events: [TimelinePresenceEvent]) -> WeekDaySummary {
        var splitMinutes = 0
        var firstCheckIn: Date?
        var lastCheckIn: Date?

        for entry in entries {
            if let currentFirst = firstCheckIn {
                if entry.timestamp < currentFirst { firstCheckIn = entry.timestamp }
            } else {
                firstCheckIn = entry.timestamp
            }
            if let currentLast = lastCheckIn {
                if entry.timestamp > currentLast { lastCheckIn = entry.timestamp }
            } else {
                lastCheckIn = entry.timestamp
            }
            for split in entry.splits {
                splitMinutes += split.minutes
            }
        }

        return WeekDaySummary(
            day: day,
            entryCount: entries.count,
            splitMinutes: splitMinutes,
            firstCheckIn: firstCheckIn,
            lastCheckIn: lastCheckIn,
            eventCount: events.count)
    }
}

/// Time-of-day and duration formatting pinned to an explicit service display zone.
public enum TimelineFormatting {
    /// Formats a UTC instant as a short time-of-day (for example `"9:05 AM"`)
    /// in the given display zone.
    public static func formatTime(_ date: Date,
                                  in timeZone: TimeZone,
                                  locale: Locale? = nil) -> String {
        let formatter = DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        if let locale {
            formatter.locale = locale
        }
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// Formats a duration in minutes as `"45m"`, `"2h"`, or `"1h 30m"`,
    /// mirroring the web timeline's `formatMinutes`.
    public static func formatMinutes(_ minutes: Int) -> String {
        let clamped = max(0, minutes)
        if clamped < 60 {
            return "\(clamped)m"
        }
        let hours = clamped / 60
        let remainder = clamped % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }
}

extension HeedISO8601 {
    /// Decodes an optional lenient UTC timestamp stored under `key`, returning
    /// `nil` when the key is missing or explicitly `null`.
    static func decodeOptionalLenientUTC<Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>,
        key: Key
    ) throws -> Date? {
        guard let raw = try container.decodeIfPresent(String.self, forKey: key) else {
            return nil
        }
        guard let date = lenientDate(from: raw) else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: container,
                debugDescription: "not an ISO-8601 UTC timestamp: \(raw)")
        }
        return date
    }
}
