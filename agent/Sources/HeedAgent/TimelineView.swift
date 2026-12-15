import AppKit
import SwiftUI

/// Read-only native macOS timeline view mirroring the web timeline in Day and
/// Week modes.
///
/// All dates, times, day bounds, and presence bands are rendered strictly in
/// `viewModel.displayZone` (the Heed service's configured display zone). When
/// `displayZone` has not resolved yet or failed, this view only renders loading
/// or error states and never falls back to the device time zone.
public struct TimelineView: View {
    @ObservedObject public var viewModel: TimelineViewModel
    private let autoLoadOnAppear: Bool

    /// Creates a timeline view backed by `viewModel`.
    public init(viewModel: TimelineViewModel) {
        self.viewModel = viewModel
        self.autoLoadOnAppear = true
    }

    init(viewModel: TimelineViewModel, autoLoadOnAppear: Bool) {
        self.viewModel = viewModel
        self.autoLoadOnAppear = autoLoadOnAppear
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentArea
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 720, minHeight: 560)
        .task {
            guard autoLoadOnAppear else { return }
            if case .loading = viewModel.phase,
               viewModel.displayZone == nil,
               viewModel.dayEntries.isEmpty,
               viewModel.dayEvents.isEmpty,
               viewModel.weekSummaries.isEmpty {
                await viewModel.load()
            }
        }
    }

    // MARK: - Header

    private var canNavigate: Bool {
        viewModel.displayZone != nil && viewModel.anchor != nil
    }

    private var modeBinding: Binding<TimelineMode> {
        Binding(
            get: { viewModel.mode },
            set: { _ = viewModel.setMode($0) }
        )
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Timeline")
                        .font(.title2.weight(.semibold))
                    if let zone = viewModel.displayZone {
                        Text(zone.identifier)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 12)

                Picker("Timeline mode", selection: modeBinding) {
                    Text("Day").tag(TimelineMode.day)
                    Text("Week").tag(TimelineMode.week)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)
                .accessibilityLabel("Timeline mode")

                Button {
                    _ = viewModel.retry()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh timeline")
            }

            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        _ = viewModel.previous()
                    } label: {
                        Label("Prev", systemImage: "chevron.left")
                    }
                    .disabled(!canNavigate)
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .accessibilityLabel(viewModel.mode == .day ? "Previous day" : "Previous week")

                    Button("Today") {
                        _ = viewModel.today()
                    }
                    .disabled(!canNavigate)
                    .accessibilityLabel("Go to today")

                    Button {
                        _ = viewModel.next()
                    } label: {
                        HStack(spacing: 4) {
                            Text("Next")
                            Image(systemName: "chevron.right")
                        }
                    }
                    .disabled(!canNavigate)
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .accessibilityLabel(viewModel.mode == .day ? "Next day" : "Next week")
                }

                Spacer(minLength: 12)

                if !viewModel.periodLabel.isEmpty {
                    Text(viewModel.periodLabel)
                        .font(.headline)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - Content Routing

    @ViewBuilder
    private var contentArea: some View {
        switch viewModel.phase {
        case .loading:
            loadingView

        case .failed(let message):
            failedView(message: message)

        case .loaded:
            if let zone = viewModel.displayZone {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch viewModel.mode {
                        case .day:
                            if let anchor = viewModel.anchor {
                                presenceBandsCard(anchor: anchor, zone: zone)
                                dayTimelineCard(zone: zone)
                            } else {
                                failedView(message: "The active day could not be resolved.")
                            }
                        case .week:
                            weekDaysCard(zone: zone)
                            weekRollupCard
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                failedView(message: "The Heed service display zone is unavailable.")
            }
        }
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("Loading timeline...")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func failedView(message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title)
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Retry") {
                _ = viewModel.retry()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: - Day Mode: Presence Bands Card

    private func presenceBandsCard(anchor: TimelineDay, zone: TimeZone) -> some View {
        let bands = viewModel.dayBands
        let metaText = bands.isEmpty
            ? "0 bands"
            : "\(bands.count) \(bands.count == 1 ? "band" : "bands") \u{00B7} \(TimelineFormatting.formatMinutes(viewModel.totalBandMinutes)) covered"

        return TimelineCard(title: "Presence bands", meta: metaText) {
            if bands.isEmpty {
                Text("No presence windows recorded for this day.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    presenceTrack(bands: bands, anchor: anchor, zone: zone)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(bands) { band in
                            HStack(spacing: 12) {
                                Text("\(TimelineFormatting.formatTime(band.start, in: zone)) - \(TimelineFormatting.formatTime(band.end, in: zone))")
                                    .font(.callout.weight(.medium))
                                    .monospacedDigit()
                                Spacer()
                                Text(TimelineFormatting.formatMinutes(band.minutes))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .monospacedDigit()
                            }
                            .padding(.vertical, 7)
                            .padding(.horizontal, 11)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.accentColor.opacity(0.08))
                            )
                            .overlay(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(Color.accentColor)
                                    .frame(width: 3)
                                    .padding(.vertical, 1)
                            }
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.accentColor.opacity(0.25), lineWidth: 1)
                            )
                        }
                    }
                }
            }
        }
    }

    private func presenceTrack(bands: [PresenceBand], anchor: TimelineDay, zone: TimeZone) -> some View {
        let fractions = Self.bandFractions(bands: bands, day: anchor, in: zone)
        let tickLabels = Self.hourTickLabels(for: anchor, in: zone)

        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.14))

                    ForEach(Array(fractions.enumerated()), id: \.offset) { _, segment in
                        let rawWidth = (segment.end - segment.start) * geo.size.width
                        let width = max(3, rawWidth)
                        let maxX = max(0, geo.size.width - width)
                        let x = min(segment.start * geo.size.width, maxX)

                        Rectangle()
                            .fill(Color.accentColor.opacity(0.85))
                            .frame(width: width, height: geo.size.height)
                            .offset(x: x)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                )
            }
            .frame(height: 22)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Presence bands track")
            .accessibilityValue(Self.bandTrackAccessibilitySummary(
                bands: bands,
                totalMinutes: viewModel.totalBandMinutes,
                in: zone))

            HStack {
                ForEach(Array(tickLabels.enumerated()), id: \.offset) { index, label in
                    if index > 0 {
                        Spacer()
                    }
                    Text(label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .accessibilityHidden(true)
        }
    }

    // MARK: - Day Mode: Chronological Timeline Card

    private func dayTimelineCard(zone: TimeZone) -> some View {
        let items = viewModel.mergedDayItems
        let entryCount = viewModel.dayEntries.count
        let eventCount = viewModel.dayEvents.count
        let metaText = "\(entryCount) \(entryCount == 1 ? "check-in" : "check-ins") \u{00B7} \(eventCount) \(eventCount == 1 ? "presence event" : "presence events")"

        return TimelineCard(title: "Timeline", meta: metaText) {
            if items.isEmpty {
                Text("No check-ins or presence events this day.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if viewModel.dayEntries.isEmpty {
                        Text("No check-ins this day.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 2)
                    }

                    ForEach(items) { item in
                        switch item {
                        case .event(let event):
                            presenceEventRow(event, zone: zone)
                        case .entry(let entry):
                            checkInRow(entry, zone: zone)
                        }
                    }
                }
            }
        }
    }

    private func presenceEventRow(_ event: TimelinePresenceEvent, zone: TimeZone) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(TimelineFormatting.formatTime(event.timestamp, in: zone))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: 76, alignment: .leading)

            HStack(spacing: 7) {
                Circle()
                    .fill(Self.presenceColor(for: event.eventType))
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(Self.presenceLabel(for: event))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
    }

    private func checkInRow(_ entry: TimelineEntry, zone: TimeZone) -> some View {
        let trimmedNotes = entry.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasWindow = entry.windowStart != nil && entry.windowEnd != nil

        return HStack(alignment: .top, spacing: 12) {
            Text(TimelineFormatting.formatTime(entry.timestamp, in: zone))
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .frame(width: 76, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                if entry.correctsId != nil || entry.parsed == false {
                    HStack(spacing: 6) {
                        if let correctsId = entry.correctsId {
                            TimelineBadge(text: "Correction", tint: .purple)
                                .help("Corrects \(correctsId)")
                        }
                        if entry.parsed == false {
                            TimelineBadge(text: "Unparsed", tint: .orange)
                        }
                    }
                }

                if trimmedNotes.isEmpty {
                    Text("(no notes)")
                        .font(.body)
                        .italic()
                        .foregroundStyle(.secondary)
                } else {
                    Text(entry.notes)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !entry.splits.isEmpty || hasWindow {
                    HStack(alignment: .center, spacing: 8) {
                        if !entry.splits.isEmpty {
                            TimelineChipFlowLayout(spacing: 6) {
                                ForEach(Array(entry.splits.enumerated()), id: \.offset) { _, split in
                                    Text("\(split.subTaskId) - \(split.minutes)m")
                                        .font(.caption.weight(.medium))
                                        .monospacedDigit()
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule()
                                                .fill(Color.accentColor.opacity(0.12))
                                        )
                                        .overlay(
                                            Capsule()
                                                .stroke(Color.accentColor.opacity(0.3), lineWidth: 1)
                                        )
                                }
                            }
                        }

                        Spacer(minLength: 8)

                        if let windowStart = entry.windowStart, let windowEnd = entry.windowEnd {
                            Text("Window \(TimelineFormatting.formatTime(windowStart, in: zone)) - \(TimelineFormatting.formatTime(windowEnd, in: zone))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.6))
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.accentColor)
                .frame(width: 3)
                .padding(.vertical, 1)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }

    // MARK: - Week Mode: Days Card

    private func weekDaysCard(zone: TimeZone) -> some View {
        let totalCheckIns = viewModel.totalWeekCheckIns
        let totalEvents = viewModel.weekSummaries.reduce(0) { $0 + $1.eventCount }
        let metaText = "\(totalCheckIns) \(totalCheckIns == 1 ? "check-in" : "check-ins") \u{00B7} \(TimelineFormatting.formatMinutes(viewModel.totalWeekSplitMinutes)) split time"

        return TimelineCard(title: "Days", meta: metaText) {
            VStack(alignment: .leading, spacing: 8) {
                if totalCheckIns == 0 {
                    Text(totalEvents == 0
                         ? "No check-ins or presence events this week."
                         : "No check-ins this week.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)
                }

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(viewModel.weekSummaries) { summary in
                        WeekDayRowButton(
                            summary: summary,
                            isToday: summary.day == viewModel.todayDay,
                            zone: zone
                        ) {
                            _ = viewModel.select(day: summary.day)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Week Mode: Weekly Rollup Card

    @ViewBuilder
    private var weekRollupCard: some View {
        if viewModel.isCurrentWeek, let rollup = viewModel.rollup {
            let rangePrefix = (!rollup.weekStart.isEmpty && !rollup.weekEnd.isEmpty)
                ? "\(rollup.weekStart) - \(rollup.weekEnd) \u{00B7} "
                : ""
            let metaText = "\(rangePrefix)\(TimelineFormatting.formatMinutes(rollup.totalMinutes)) total"

            TimelineCard(title: "Weekly rollup", meta: metaText) {
                if rollup.subTasks.isEmpty && rollup.unplannedMinutes == 0 {
                    Text("No rollup time recorded for the current week yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    let maxMinutes = max(
                        1,
                        max(rollup.unplannedMinutes, rollup.subTasks.map(\.recordedMinutes).max() ?? 0)
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(rollup.subTasks) { subTask in
                            rollupRow(
                                idChip: subTask.subTaskId.isEmpty ? nil : subTask.subTaskId,
                                title: subTask.subTaskTitle.isEmpty ? subTask.subTaskId : subTask.subTaskTitle,
                                minutes: subTask.recordedMinutes,
                                maxMinutes: maxMinutes,
                                barTint: Color.accentColor
                            )
                        }

                        if !rollup.subTasks.isEmpty {
                            Divider()
                        }

                        rollupRow(
                            idChip: nil,
                            title: "Unplanned",
                            minutes: rollup.unplannedMinutes,
                            maxMinutes: maxMinutes,
                            barTint: .orange
                        )
                    }
                }
            }
        } else {
            TimelineCard(title: "Weekly rollup", meta: nil) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Rollup totals from /week are available for the current week only.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Go to current week") {
                        _ = viewModel.today()
                        _ = viewModel.setMode(.week)
                    }
                }
            }
        }
    }

    private func rollupRow(
        idChip: String?,
        title: String,
        minutes: Int,
        maxMinutes: Int,
        barTint: Color
    ) -> some View {
        let fraction = min(1.0, max(0.0, Double(max(0, minutes)) / Double(max(1, maxMinutes))))

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let idChip {
                    Text(idChip)
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.accentColor.opacity(0.12))
                        )
                }

                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                Text("\(TimelineFormatting.formatMinutes(minutes)) (\(minutes)m)")
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.secondary.opacity(0.14))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(barTint.opacity(0.85))
                        .frame(width: geo.size.width * fraction)
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
    }

    // MARK: - Service-Zone Helpers (Testable)

    static func bandFractions(
        bands: [PresenceBand],
        day: TimelineDay,
        in zone: TimeZone
    ) -> [(start: Double, end: Double)] {
        let bounds = day.bounds(in: zone)
        let span = max(1.0, bounds.end.timeIntervalSince(bounds.start))
        return bands.map { band in
            let start = max(0.0, min(1.0, band.start.timeIntervalSince(bounds.start) / span))
            let end = max(start, min(1.0, band.end.timeIntervalSince(bounds.start) / span))
            return (start: start, end: end)
        }
    }

    static func hourTickLabels(
        for day: TimelineDay,
        in zone: TimeZone,
        locale: Locale? = nil
    ) -> [String] {
        [0, 6, 12, 18, 24].map { hour in
            TimelineFormatting.formatTime(
                tickDate(day: day, hour: hour, in: zone),
                in: zone,
                locale: locale)
        }
    }

    static func tickDate(day: TimelineDay, hour: Int, in zone: TimeZone) -> Date {
        let bounds = day.bounds(in: zone)
        if hour == 0 { return bounds.start }
        if hour == 24 { return bounds.end }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var components = DateComponents()
        components.year = day.year
        components.month = day.month
        components.day = day.day
        components.hour = hour
        components.minute = 0
        components.second = 0
        return calendar.date(from: components) ?? bounds.start.addingTimeInterval(Double(hour) * 3600)
    }

    static func bandTrackAccessibilitySummary(
        bands: [PresenceBand],
        totalMinutes: Int,
        in zone: TimeZone,
        locale: Locale? = nil
    ) -> String {
        let ranges = bands.map { band in
            "\(TimelineFormatting.formatTime(band.start, in: zone, locale: locale)) to \(TimelineFormatting.formatTime(band.end, in: zone, locale: locale))"
        }.joined(separator: ", ")
        let noun = bands.count == 1 ? "band" : "bands"
        let base = "\(bands.count) presence \(noun), \(TimelineFormatting.formatMinutes(totalMinutes)) covered"
        return ranges.isEmpty ? base : "\(base): \(ranges)"
    }

    static func checkInRangeText(
        for summary: WeekDaySummary,
        in zone: TimeZone,
        locale: Locale? = nil
    ) -> String {
        guard let first = summary.firstCheckIn, let last = summary.lastCheckIn else {
            return "-"
        }
        let firstText = TimelineFormatting.formatTime(first, in: zone, locale: locale)
        if first == last {
            return firstText
        }
        let lastText = TimelineFormatting.formatTime(last, in: zone, locale: locale)
        return "\(firstText) - \(lastText)"
    }

    static func presenceColor(for eventType: PresenceEventType?) -> Color {
        switch eventType {
        case .active: .green
        case .idle: .orange
        case .locked: .gray
        case .woke: .blue
        case nil: .gray
        }
    }

    static func presenceLabel(for event: TimelinePresenceEvent) -> String {
        if let known = event.eventType {
            return known.rawValue.capitalized
        }
        let trimmed = event.type.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Event" : trimmed.capitalized
    }
}

// MARK: - Supporting Views & Layout

private struct TimelineCard<Content: View>: View {
    let title: String
    let meta: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(0.5)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if let meta {
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }
}

private struct TimelineBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(tint.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(tint.opacity(0.35), lineWidth: 1)
            )
    }
}

private struct WeekDayRowButton: View {
    let summary: WeekDaySummary
    let isToday: Bool
    let zone: TimeZone
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let rangeText = TimelineView.checkInRangeText(for: summary, in: zone)
        let checkInsText = "\(summary.entryCount) \(summary.entryCount == 1 ? "check-in" : "check-ins")"
        let splitText = TimelineFormatting.formatMinutes(summary.splitMinutes)
        let eventsText = "\(summary.eventCount) \(summary.eventCount == 1 ? "event" : "events")"
        let dayText = summary.day.weekdayDateLabel(in: zone)

        Button(action: action) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text(dayText)
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                    if isToday {
                        Text("Today")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor))
                    }
                }
                .frame(width: 152, alignment: .leading)

                Text(checkInsText)
                    .font(.callout)
                    .monospacedDigit()
                    .frame(width: 96, alignment: .leading)

                Text(splitText)
                    .font(.callout)
                    .monospacedDigit()
                    .frame(width: 76, alignment: .leading)

                Text(rangeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(eventsText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 82, alignment: .trailing)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isHovered
                          ? Color.accentColor.opacity(0.10)
                          : Color(nsColor: .textBackgroundColor).opacity(0.6))
            )
            .overlay(alignment: .leading) {
                if isToday {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Color.accentColor)
                        .frame(width: 3)
                        .padding(.vertical, 1)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(
                        isHovered ? Color.accentColor.opacity(0.4) : Color(nsColor: .separatorColor),
                        lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("\(dayText)\(isToday ? ", today" : ""), \(checkInsText), \(splitText), \(eventsText)")
    }
}

private struct TimelineChipFlowLayout: Layout {
    let spacing: CGFloat

    init(spacing: CGFloat = 6) {
        self.spacing = spacing
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var measuredWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            measuredWidth = max(measuredWidth, currentX + size.width)
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }

        return CGSize(width: measuredWidth, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: size.width, height: size.height))
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
