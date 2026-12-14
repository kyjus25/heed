import Foundation

/// Fixed endpoint and default values from HTTP-CONTRACT.md, kept in one
/// place so the agent and the contract cannot drift silently.
public enum HeedDefaults {
    /// Heed service base URL (single-user LAN contract).
    public static let serviceBaseURLString = "http://10.6.66.221:18765"

    /// Idle time past which presence flips to idle (FR-1 default: 15 minutes).
    public static let idleThresholdSeconds: Double = 900

    /// How often the monitor re-checks idle time while running.
    public static let tickIntervalSeconds: Double = 30

    /// `GET /state` poll interval while the service answers; mirrors the
    /// Java `StateEndpoint.POLL_INTERVAL` (60 s).
    public static let statePollIntervalSeconds: Double = 60

    /// First retry delay after a failed `GET /state`; mirrors
    /// `StateEndpoint.BACKOFF_START` (60 s). Each further failure doubles it.
    public static let stateBackoffStartSeconds: Double = 60

    /// Ceiling of the `GET /state` backoff; mirrors
    /// `StateEndpoint.BACKOFF_MAX` (10 minutes).
    public static let stateBackoffMaxSeconds: Double = 600

    /// Built-in check-in prompt used when `/state` omits the prompt text.
    public static let cannedPrompt = "What are you working on?"

    /// Built-in away-recovery prompt used when `/state` omits the text.
    public static let cannedRecoveryPrompt = "Welcome back. What were you up to while you were away?"

    /// Keychain generic-password service holding the API key.
    public static let keychainService = "org.dempsay.heed.agent"

    /// Keychain generic-password account holding the API key.
    public static let keychainAccount = "api-key"

    /// OSLog subsystem for the agent.
    public static let logSubsystem = "org.dempsay.heed.agent"
}
