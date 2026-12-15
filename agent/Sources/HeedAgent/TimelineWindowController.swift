import AppKit
import SwiftUI

/// Owns a single reusable macOS window presenting `TimelineView`.
///
/// Closing the window hides it without releasing it (`isReleasedWhenClosed = false`),
/// and calling `show()` again brings the same window back to the front and
/// triggers a fresh read-only load via `TimelineViewModel`.
@MainActor
public final class TimelineWindowController {
    private let viewModel: TimelineViewModel
    private(set) var window: NSWindow?
    private(set) var lastLoadTask: Task<Void, Never>?

    /// Creates a window controller bound to `viewModel`. Does not create the
    /// window or issue any network requests until `show()` is called.
    public init(viewModel: TimelineViewModel) {
        self.viewModel = viewModel
    }

    /// Shows the reusable timeline window, activating the app, ordering the
    /// window to the front, and triggering a fresh timeline load.
    public func show() {
        let targetWindow = window ?? makeWindow()
        if window == nil {
            window = targetWindow
        }
        NSApp?.activate(ignoringOtherApps: true)
        if targetWindow.isMiniaturized {
            targetWindow.deminiaturize(nil)
        }
        targetWindow.makeKeyAndOrderFront(nil)
        lastLoadTask = viewModel.retry()
    }

    private func makeWindow() -> NSWindow {
        let hostingController = NSHostingController(
            rootView: TimelineView(viewModel: viewModel, autoLoadOnAppear: false)
        )
        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Heed Timeline"
        newWindow.minSize = NSSize(width: 720, height: 560)
        newWindow.isReleasedWhenClosed = false
        newWindow.contentViewController = hostingController
        newWindow.center()
        return newWindow
    }
}
