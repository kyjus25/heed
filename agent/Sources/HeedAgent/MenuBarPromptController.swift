import AppKit
import Combine
import SwiftUI

/// The fallback prompt UI: a menu-bar badge that lights up while a prompt is
/// pending, and a popover that holds the prompt until it is answered (Focus
/// modes can silently swallow notifications). It also carries the persistent
/// sync warning (FR-13) while the service cannot be synced with. Thin AppKit
/// glue — every decision lives in `PromptCenter` and `SyncStatus`.
@MainActor
public final class MenuBarPromptController {
    private let center: PromptCenter
    private let syncStatus: SyncStatusModel
    private let onOpenTimeline: (@MainActor () -> Void)?
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var pendingObservation: AnyCancellable?
    private var syncObservation: AnyCancellable?

    /// Creates the status item and popover for a prompt center and the sync
    /// status it should warn about.
    public init(center: PromptCenter,
                syncStatus: SyncStatusModel,
                onOpenTimeline: (@MainActor () -> Void)? = nil) {
        self.center = center
        self.syncStatus = syncStatus
        self.onOpenTimeline = onOpenTimeline
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        popover.behavior = .transient
        let openTimelineAction: (@MainActor () -> Void)?
        if onOpenTimeline != nil {
            openTimelineAction = { @MainActor [weak self] in
                guard let self else { return }
                self.openTimeline()
            }
        } else {
            openTimelineAction = nil
        }
        popover.contentViewController = NSHostingController(
            rootView: PromptPopoverView(
                center: center,
                syncStatus: syncStatus,
                onOpenTimeline: openTimelineAction))
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        pendingObservation = center.$pending.sink { [weak self] pending in
            // `$pending` emits before the property changes; read the value
            // it carries rather than the center.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateBadge(hasPending: pending != nil, warning: self.syncStatus.status.warning)
            }
        }
        syncObservation = syncStatus.$status.sink { [weak self] status in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateBadge(hasPending: self.center.pending != nil, warning: status.warning)
            }
        }
        updateBadge(hasPending: center.pending != nil, warning: syncStatus.status.warning)
    }

    /// Opens the popover next to the status item.
    public func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    @objc private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            showPopover()
        }
    }

    private func openTimeline() {
        popover.performClose(nil)
        onOpenTimeline?()
    }

    private func updateBadge(hasPending: Bool, warning: String?) {
        guard let button = statusItem.button else { return }
        button.image = HeedIcon.menuBarImage(hasPending: hasPending, warning: warning)
        button.image?.isTemplate = false
        button.title = ""
        button.toolTip = warning ?? (hasPending ? "Heed check-in pending" : "Heed")
    }
}

/// The popover content: the pending prompt, a reply field, and one-tap
/// replies; or a short note when nothing is pending.
struct PromptPopoverView: View {
    @ObservedObject var center: PromptCenter
    @ObservedObject var syncStatus: SyncStatusModel
    let onOpenTimeline: (@MainActor () -> Void)?
    @State private var notes = ""
    @State private var initializedPromptID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let warning = syncStatus.status.warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if let prompt = center.pending {
                Text(prompt.text).font(.headline)
                if let window = prompt.awayWindow {
                    Text("Away \(window.start.formatted(date: .omitted, time: .shortened)) – \(window.end.formatted(date: .omitted, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                TextField("What are you working on?", text: $notes)
                    .onAppear {
                        guard initializedPromptID != prompt.id else { return }
                        initializedPromptID = prompt.id
                        notes = center.suggestedNotes ?? ""
                    }
                    .onSubmit(send)
                HStack {
                    Button("Send", action: send)
                        .keyboardShortcut(.defaultAction)
                    Button("Snooze 15") { answer(.snooze15) }
                    Menu("In a meeting") {
                        ForEach(PromptAnswer.meetingDurations, id: \.self) { minutes in
                            Button("\(minutes) min") { answer(.inMeeting(durationMinutes: minutes)) }
                        }
                    }
                }
                if let error = center.lastError {
                    Text(Self.message(for: error))
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } else {
                Text("No check-in pending.")
                Button("Force check-in") {
                    Task { _ = await center.forceCheckIn() }
                }
            }
            Divider()
            if let onOpenTimeline {
                Button("Timeline", action: onOpenTimeline)
            }
            Button("Quit Heed") {
                NSApp.terminate(nil)
            }
        }
        .padding()
        .frame(width: 320)
    }

    private func send() {
        answer(.checkIn(notes: notes))
    }

    private func answer(_ answer: PromptAnswer) {
        Task {
            if await center.answer(answer) == .answered {
                notes = ""
            }
        }
    }

    private static func message(for error: PromptAnswerError) -> String {
        switch error {
        case .emptyNotes: "Type a quick note first."
        case .unsupportedMeetingDuration: "That meeting length is not supported."
        case .unauthorized: "The Heed service rejected the API key."
        case .rejectedByService: "The Heed service rejected that answer."
        case .apiKeyUnavailable: "The API key could not be read."
        case .unreachable: "The Heed service is unreachable; try again."
        }
    }
}
