import Combine
import Foundation

/// Whether the agent can currently sync with the service.
public enum SyncState: Sendable, Equatable {
    /// The last sync attempt succeeded (or none has failed yet).
    case online

    /// The service could not be reached or failed transiently; queued data
    /// is retained and retried.
    case unreachable(reason: String)

    /// The service rejected the API key (401); synchronization has stopped.
    case unauthorized

    /// The API key could not be read from the Keychain.
    case apiKeyUnavailable
}

/// The sync state plus the number of items waiting in the offline queue.
public struct SyncStatus: Sendable, Equatable {
    public let state: SyncState
    public let queuedCount: Int

    public init(state: SyncState, queuedCount: Int) {
        self.state = state
        self.queuedCount = queuedCount
    }

    /// Status before anything has been attempted.
    public static let initial = SyncStatus(state: .online, queuedCount: 0)

    /// The persistent menu-bar warning text, or nil while sync is healthy.
    public var warning: String? {
        let queued = queuedCount == 1 ? "1 item queued" : "\(queuedCount) items queued"
        switch state {
        case .online:
            return nil
        case .unreachable:
            return "Service unreachable — \(queued) locally."
        case .unauthorized:
            return "Service rejected the API key — sync stopped, \(queued) locally."
        case .apiKeyUnavailable:
            return "API key not found in Keychain — sync paused, \(queued) locally."
        }
    }
}

/// Receives sync status changes for display.
@MainActor
public protocol SyncStatusReceiving: AnyObject, Sendable {
    /// Called whenever the sync state or queue size changes.
    func update(_ status: SyncStatus)
}

/// Observable sync status for the menu-bar UI. Logic only — no AppKit.
@MainActor
public final class SyncStatusModel: ObservableObject, SyncStatusReceiving {
    /// The latest status.
    @Published public private(set) var status = SyncStatus.initial

    public init() {}

    public func update(_ status: SyncStatus) {
        self.status = status
    }
}

/// Chooses the menu-bar symbol: a sync warning outranks everything because
/// it must stay visible until sync recovers; then a pending prompt; then idle.
public enum MenuBarAppearance {
    public static func symbolName(hasPending: Bool, warning: String?) -> String {
        if warning != nil { return "exclamationmark.triangle.fill" }
        return hasPending ? "bell.badge.fill" : "bell"
    }
}
