import AppKit
import Foundation
import HeedAgent

/// Wires the real sensing sources, state poller, and prompt UI together and
/// runs the app loop. All decisions live in `HeedAgent`; this file only
/// composes them.
@MainActor
@main
struct HeedAgentMain {
    static func main() {
        // The service base URL comes from the first source that supplies
        // one: HEED_SERVICE_URL, then ~/.config/heed/service-url, then the
        // built-in default. An explicitly configured but invalid value fails
        // closed rather than silently talking to the default address.
        let baseURL: URL
        do {
            baseURL = try ServiceURLResolver(log: { note($0) }).resolve()
        } catch let error as ServiceURLError {
            fail("invalid service base URL (\(error)); set \(ServiceURLResolver.environmentVariable) or write ~/.config/heed/service-url", code: 1)
        } catch {
            fail("cannot resolve service base URL: \(error)", code: 1)
        }
        // The API key is read from the first source that supplies one:
        // HEED_API_KEY, then ~/.config/heed/api-key (0600, current user),
        // then the Keychain last (it can trip endpoint-security tooling).
        // Warnings (e.g. a skipped unsafe key file) go to stderr.
        let apiKeyProvider = ChainedApiKeyProvider(log: { note($0) })
        do {
            _ = try apiKeyProvider.apiKey()
        } catch {
            // Not fatal: data queues locally and the menu bar warns until a
            // key exists. Add one with: security add-generic-password -s
            // \(HeedDefaults.keychainService) -a \(HeedDefaults.keychainAccount) -w
            note("cannot read API key (\(error)); set \(ChainedApiKeyProvider.environmentVariable), write ~/.config/heed/api-key (mode 0600), or add it to the Keychain: security add-generic-password -s \(HeedDefaults.keychainService) -a \(HeedDefaults.keychainAccount) -w")
        }

        // Cached backend configuration (if any) seeds the presence idle
        // threshold and queue retention; the state poller applies later
        // changes to prompt gating.
        let configStore = FileConfigStore()
        var idleThreshold = HeedDefaults.idleThresholdSeconds
        var retention = AgentConfig.defaults.offlineQueueRetentionSeconds
        do {
            if let cached = try configStore.load() {
                idleThreshold = cached.config.idleThresholdSeconds
                retention = cached.config.offlineQueueRetentionSeconds
            }
        } catch {
            note("config cache unreadable, using defaults: \(error)")
        }

        // Events, entries, and replies go through the sync coordinator: sent
        // live while the service answers, queued on disk when it does not.
        let syncStatus = SyncStatusModel()
        let answerer = HttpPromptAnswerer(baseURL: baseURL, apiKeyProvider: apiKeyProvider)
        let coordinator = SyncCoordinator(
            queue: OfflineQueue(store: FileQueueStore()),
            eventSender: HttpEventSender(baseURL: baseURL, apiKeyProvider: apiKeyProvider),
            delivery: answerer,
            status: syncStatus,
            retentionSeconds: retention)

        let idleProvider = SystemIdleTimeProvider()
        let monitor = PresenceMonitor(
            idleProvider: idleProvider,
            idleThresholdSeconds: idleThreshold,
            sender: coordinator)
        let observer = SystemPresenceObserver(monitor: monitor)
        observer.start()

        let prompter = UserNotificationPrompter()
        let center = PromptCenter(notifier: prompter, answerer: coordinator)
        let timelineFetcher = HttpTimelineFetcher(baseURL: baseURL, apiKeyProvider: apiKeyProvider)
        let timelineViewModel = TimelineViewModel(fetcher: timelineFetcher)
        let timelineWindow = TimelineWindowController(viewModel: timelineViewModel)
        let menuBar = MenuBarPromptController(
            center: center,
            syncStatus: syncStatus,
            onOpenTimeline: { timelineWindow.show() })
        let poller = StatePoller(
            fetcher: HttpStateFetcher(baseURL: baseURL, apiKeyProvider: apiKeyProvider),
            configStore: configStore,
            presence: monitor,
            idle: idleProvider,
            sink: center,
            sync: coordinator)
        // While the service is unreachable the local 45-minute timer prompts.
        let offlineScheduler = OfflinePromptScheduler(
            presence: monitor,
            idle: idleProvider,
            config: poller,
            offline: coordinator,
            sink: center)
        prompter.onAnswer = { answer, promptID in
            _ = await center.answer(answer, promptID: promptID)
        }
        prompter.onOpen = { menuBar.showPopover() }
        center.onAnswerAccepted = { answer, date in
            await offlineScheduler.noteAnswer(answer, at: date)
        }
        // The service needs a fresh look after every answer, so the same
        // prompt is not offered twice.
        center.onAnswered = { _ = await poller.poll() }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        Task { await prompter.start() }
        Task { await coordinator.start() }
        Task { await runPresence(monitor) }
        // A 401 halts polling; the coordinator then shows the menu-bar
        // warning and keeps queueing locally.
        Task { await poller.run() }
        Task { await offlineScheduler.run() }
        withExtendedLifetime((observer, menuBar, timelineWindow)) {
            app.run()
        }
    }

    private static func runPresence(_ monitor: PresenceMonitor) async {
        await monitor.start()
        while !Task.isCancelled {
            do {
                try await Task.sleep(
                    nanoseconds: UInt64(HeedDefaults.tickIntervalSeconds * 1_000_000_000))
            } catch {
                // Task cancelled at shutdown; leave the loop.
                break
            }
            await monitor.tick()
        }
    }

    private nonisolated static func note(_ message: String) {
        FileHandle.standardError.write(Data("heed-agent: \(message)\n".utf8))
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        note(message)
        exit(code)
    }
}
