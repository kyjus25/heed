# TODO — Heed

The task list is [GitHub Issues](https://github.com/sdempsay/heed/issues). Status lives on GitHub, not in this file.

---

The list below is frozen history (pre-2026-12-14). Do not edit it; file or update a GitHub issue instead.

## Groundwork

- [x] 1. Confirm release-blocking decisions (non-code)
  - AC: Work-security-policy sign-off for a self-built menu-bar app calling the Studio over LAN is confirmed and recorded (PRD §7); Swift agent repo name/location decided; both answers folded into PRD.md.

## Studio service (Java 21, this repo)

- [x] 2. Service skeleton, config, and LAN bind
  - AC: `mvn verify` passes; JDK `com.sun.net.httpserver.HttpServer` starts via a thin adapter (no framework); binds to the configured LAN interface (never 0.0.0.0); config covers working hours (default Mon–Fri 08:00–17:00 `America/Chicago`), Ollama URL, API key, idle threshold (default 15 min); server starts and stops cleanly in a test.
- [x] 3. Domain model and Aether store ports
  - AC: Models for presence events, check-in entries (supporting multiple sub-tasks with a split), and mapping records (with snapshot fields for sub-task id + title); store ports for each; append-only semantics enforced at the service layer (no update/delete paths); unit tests pass against `aether-store-memory` (FR-6, FR-10, FR-14).
- [x] 4. API auth and clock handling
  - AC: Shared API-key header required on every endpoint; missing/wrong key yields 401; per-agent keys supported for revocation; all timestamps stored as UTC instants plus zone; presence-window derivation applies a configurable clock-skew guard between agent and Studio clocks, with tests for skewed input.
- [x] 5. Presence events endpoint (`POST /events`)
  - AC: Accepts batched presence transitions (active/idle/locked/woke); each event carries an agent-generated id and is persisted via the store port; resubmitting a known id is a silent no-op (dedup verified by test replaying a batch twice); events are accepted all day, independent of working hours (FR-9).
- [x] 6. Check-in entries endpoint (`POST /entries`)
  - AC: Stores timestamp, presence window, elapsed derived from that window (never a user-supplied wall-clock estimate), notes, and sub-task split; accepts entries with no sub-task mapping; correction of an entry appends a new entry referencing the original id (FR-3, FR-6, FR-11, FR-14); tests cover split entries and correction append.
- [x] 7. Scheduler and prompt policy (`GET /state`)
  - AC: Returns policy (`ask` / `quiet` / away-recovery) plus open SP sub-tasks; cadence counts 45 minutes of *active presence* since the last check-in (not wall clock); weekends skipped; outside working hours the service never prompts on a schedule (policy only `quiet` or active-machine prompts); documented poll interval and backoff for when the service is down; tests for each policy outcome and working-hours boundary.
- [x] 8. Away-recovery flow (FR-2)
  - AC: After away > 30 minutes, policy switches to a recovery question covering the away window; a due prompt is held until a configurable input lull (seconds without typing); contract supports one-tap "snooze 15" and "in a meeting" replies; tests cover transition into/out of away and lull holding.
- [x] 9. Ollama prompt phrasing and reply parsing
  - AC: Prompt phrasing and reply parsing call Ollama with a short timeout; unreachable or slow Ollama falls back to canned prompts and raw-text storage with `parsed: false` — entries are never dropped and are accepted while Ollama is down (FR-4, FR-5); tests stub Ollama down/degraded/slow.
- [x] 10. Re-parse sweep
  - AC: On Ollama recovery, a sweep re-parses entries flagged `parsed: false` into structured records without altering the append-only originals; sweep is test-covered with a memory store.
- [x] 11. Daily summarization and sub-task mapping (FR-11)
  - AC: Job triggers on the first active event of the day and catches up for missed days; maps the previous day's entries to SP sub-tasks; mapping records are separate append-only records that snapshot sub-task id and title at mapping time; unmatched work is batched into exactly one no-carrier post per day; tests cover catch-up and snapshot immutability.
- [x] 12. Weekly rollup (`GET /week` + Markdown artifact)
  - AC: Rollup reads the store, maps entries to SP sub-tasks, and lists planned-vs-recorded time plus unplanned time; JSON served at `GET /week`; Markdown report is the pitch artifact; a review/redact step must pass before any rollup leaves the machine (FR-7); tests include an unplanned-time case and redaction gating.
- [x] 13. Presence-event retention/archiving (FR-15)
  - AC: Once raw presence events are rolled into entries, an archiving job retires them from the live append-only store per configuration; entries and mappings remain intact and queryable; verified by test showing store growth stops after archiving.
- [x] 18. Derive check-in window from stored presence events (Shawn decision, 2026-12-08)
  - AC: The service computes the check-in window from stored presence events rather than trusting agent-reported bounds; the clock-skew guard stays as a sanity check on incoming timestamps; tests cover window derivation from events and skewed-timestamp rejection.
- [x] 19. Read-only Jira sub-task catalog (`SubTaskCatalog` port) (Shawn decision, 2026-12-08)
  - AC: A `SubTaskCatalog` interface hides the SP sub-task source behind a port with a fake for tests, so the daily job and `/state` never depend on Jira being reachable; the production implementation is a read-only Jira client (no writes to Jira, ever); credentials come from config or environment variables and are never committed; any new dependency is flagged in the review request; `DailySummarizer` and `StateEndpoint` consume the catalog instead of deriving known sub-tasks from mapping history alone.

## OSGi module shape (mirror no-carrier) [Shawn, 2026-12-09]

- [x] 26. Aggregator + bundle build
  - AC: the root pom is packaging=pom with a heed-app module holding the current sources unchanged.
  - AC: the parent switches to dempsay-felix-parent 1.0.0, and the heed-app jar has bnd Bundle-SymbolicName and Import-Package headers.
  - AC: mvn verify is green, all tests pass, and checkstyle is clean.

- [ ] 27. Extract heed-api and heed-core
  - AC: domain records and enums move to heed-api (`org.dempsay.heed.api`).
  - AC: store ports, SubTaskCatalog, HeedConfig, and services move to heed-core (`.core.port`, `.core.config`, `.core.service`).
  - AC: no package is split across bundles, and each module sets `felix.bundle.exportcontents`.
  - AC: no HTTP or Jackson imports in api or core. `mvn verify` is green.

- [ ] 28. Extract heed-store
  - AC: Aether store adapters and HeedStoreFactory live in heed-store (`org.dempsay.heed.store`), and launcher/tests get stores from the factory.
  - AC: bundle headers verified, and `mvn verify` is green.

- [x] 29. Exec jar + Docker alignment
  - AC: heed-app attaches a shaded `-exec` jar with Main-Class `org.dempsay.heed.app.HeedLauncher`, and the main artifact stays a bundle.
  - AC: Dockerfile is runtime-only and copies the host-built `-exec` jar with no Maven stage.
  - AC: compose health check and README use `java -jar`, and HealthProbe honors `HEED_PORT`.
  - Done 2026-12-09: maven-shade-plugin attaches `heed-app-1.1.0-SNAPSHOT-exec.jar` (Main-Class `org.dempsay.heed.HeedLauncher` — the actual launcher package; the AC's `org.dempsay.heed.app` name predates the module extraction and was not applied); main artifact remains the bnd bundle. Dockerfile is runtime-only and copies the host-built `-exec` jar. Compose health check and README run `java -jar ... --probe`; `HeedLauncher --probe` delegates to `HealthProbe`, which already honors `HEED_PORT`.

## Docker deployment (Java Studio service only)

- [ ] 30. Maintain a restrictive Docker build context
  - AC: Keep `.dockerignore` limited to the Dockerfile and the host-built executable jar; exclude repository metadata, build directories, and secrets from the Docker build context.

- [ ] 31. Make the executable-jar Docker copy unambiguous
  - AC: Ensure `COPY heed-app/target/*-exec.jar` cannot fail or select the wrong artifact when multiple executable jars exist; either use an unambiguous artifact name or require and document a clean build immediately before `docker build`.

- [ ] 32. Add Docker/launcher verification coverage
  - AC: Add a focused test or smoke check covering `HeedLauncher --probe`, including the `HEED_PORT` override and a failing probe against an unavailable service.

- [x] 20. Production launcher and environment configuration
  - AC: Add a production Java launcher for the Studio service; configuration is sourced from environment variables with documented defaults for bind address, port (`18765`), data directory (`/data`), API-key file, Ollama URL (`http://host.docker.internal:11434`), Ollama model, and time zone; startup fails closed for missing/invalid secrets and rejects wildcard binds; shutdown is clean and observable.

- [x] 21. Health endpoint and container-safe service wiring
  - AC: Add an authenticated-independent `GET /health` endpoint for Docker health checks; it reports service liveness without requiring Ollama or Jira; wire the launcher to create the filesystem-backed stores, register all production HTTP endpoints, and close resources cleanly on shutdown.

- [x] 22. Verify Aether filesystem persistence
  - AC: Use the existing Aether filesystem-store dependency/API for entries, presence events, mappings, and deduplication records; persist them below the configured data directory; add tests proving data survives service restart and that the configured directory is not silently replaced by an in-memory store.

- [x] 23. Build a minimal secure Java runtime image
  - AC: Add a Dockerfile using Java 21 runtime components only where practical; run as an unprivileged user; copy only the required application artifact and runtime files; expose port `18765`; define an HTTP health check against `/health`; do not bake API keys, Jira credentials, or mutable data into the image.

- [x] 24. Add Docker Compose deployment configuration
  - AC: Add a Compose file that mounts a persistent host volume to `/data`, mounts the API key as a read-only secret/file, publishes the configured LAN port, supplies `host.docker.internal` access to Ollama, applies restart and health-check policy, and documents that the native Swift agent remains outside Docker on macOS.

- [ ] 25. End-to-end Docker verification and operations documentation
  - AC: Build and start the container locally; verify `/health`, authenticated `/state`, event/entry persistence across restart, Ollama-unavailable behavior, API-key rejection, and volume permissions; document build, startup, upgrade, backup/restore, logs, shutdown, and troubleshooting commands without exposing secrets.

## Mac agent (Swift, macOS 14+ menu-bar app — repo location from item 1)

- [x] 14. Presence sensing and event emission
  - AC: Idle time via `CGEventSource` and lock/sleep/wake via NSWorkspace notifications; no Accessibility permission required; emits batched presence events with unique ids and UTC timestamps to `POST /events`; unit-testable sensing logic.
- [x] 15. Prompt UI and policy polling
  - AC: Polls `GET /state` at the documented interval with backoff; prompts only when policy says ask **and** the machine is active; prompts surface as native notifications with a quick-reply field, plus a menu-bar badge/popover that holds a pending prompt until answered; idle beyond the configured threshold suppresses prompts (FR-1).
  - Done 2026-12-09: `StatePoller` polls every 60 s (backoff 60 s doubling to 10 min with jitter, per `StateEndpoint`); `PromptGate` + `PromptCenter` + `UserNotificationPrompter` + `MenuBarPromptController`. Notifications need an app bundle (no-op in the bare binary; the menu-bar popover still carries the prompt). Offline local timer, queueing, and Keychain remain item 16.
- [x] 16. Offline mode, queue, and Keychain auth (FR-12, FR-13)
  - AC: When the Studio is unreachable, the agent prompts on a local 45-minute active timer with canned prompts; answers and presence events queue locally with unique ids and UTC timestamps and flush in order on reconnect (service dedup prevents double-counting); queue is capped at 14 days and a menu-bar warning appears if the queue cannot sync; the API key is read from the macOS Keychain, never a plaintext config file.
  - Done 2026-12-09: `SyncCoordinator` sends live and queues to `~/Library/Application Support/Heed/offline-queue.json` (0600, 14-day/backend retention) when the Studio is unreachable, flushing events → entries → replies on the next successful `/state`; `OfflinePromptScheduler` prompts on a local 45-minute active timer with canned prompts while offline (cached config, working hours, idle/lock gating); persistent menu-bar warning while sync fails; `KeychainApiKeyProvider` replaces the plaintext file provider (no fallback). Offline away-recovery prompting is not implemented (not in the AC).

## Documentation

- [ ] 33. Reconcile Docker build documentation
  - AC: Use one documented host build command consistently in the README, Dockerfile comments, and operational instructions; currently the Dockerfile requires `mvn clean install` while the general README build section says `mvn install`.

- [x] 17. README
  - AC: Written after the service skeleton exists so jokes reference real behavior; carries the same voice as the `exceptional` and `no-carrier` READMEs (hook, vibe section, self-aware humor about check-ins that ping you when you're gone, light technical voice — not corporate, not dry); documents build, run, and the HTTP contract.

## Housekeeping

- [ ] 34. Correct stale TODO 29 history
  - AC: Remove or correct the stale `Changes not committed, per instruction` wording in the TODO 29 history entry in `ACTIONS.md`.

- [x] Untrack `target/` build artifacts (41 files tracked since the baseline commit) and add a `.gitignore` for it (found during the TODO 2 code review, 2026-12-07). (Landed 50f5dc6.)
- [x] Restore the dropped tests: multiple sub-task splits, correction-append, and negative split minutes rejected (dropped during the item-3 Aether follow-up, 2026-12-07). Item-6 endpoint tests now cover multiple splits, correction append, and negative split minutes; confirm and tick. (Confirmed 2026-12-09: covered by `CheckInEntriesEndpointTest` — `acceptsEntryWithSplits`, `correctionAppendsNewEntryReferencingOriginal`, and the negative-split case in `rejectsMalformedEntry`; `mvn verify` green.)
- [x] Rename the Maven coordinates and Java package from pulse-check to heed (drift noted in the item-3 follow-up, 2026-12-07). Landed: coordinates are now `org.dempsay.heed:heed`, package `org.dempsay.heed`.
- [x] Clock-skew guard on `/entries` and `/events` (Peyton review blocker, 2026-12-07): pass Clock + maxClockSkew into both endpoints; reject (400) any entry whose windowEnd or timestamp is later than now + maxClockSkew; add a skewed-entry test. Land as its own commit before item 8. PRD question for Shawn: should the service derive the window from stored presence events instead of trusting agent bounds? (Landed 36c3112.)
- [x] `Aether*Store.findById` (all three) lists the whole store and filters it; endpoints call it once per id — O(n) per event. Use the store's get-by-id if Aether has one, or note for item 13 (Peyton review, 2026-12-07). (Landed: all three now use `AetherResourceStore.read`; a miss is an empty success per the port contract, other failures propagate. `mvn verify` green.)
- [x] Dedup is check-then-append; safe only while HttpServer keeps its default single-thread executor. Add a comment saying so (or rely on Aether create rejecting a duplicate id) (Peyton review, 2026-12-07). (Resolved 2026-12-09: relied on Aether create rejecting a duplicate id — the port contract conflicts on an existing preferred id and both store implementations enforce it, so a racing duplicate append fails (500) rather than persisting twice; commented all three dedup sites. `mvn verify` green.)
- [x] `ApiKeys.isValid`: shared key is always accepted, so revoking one agent's key doesn't lock out a device that also has the shared key. Document that agents should get only per-agent keys; use `MessageDigest.isEqual` for constant-time comparison (Peyton review, 2026-12-07). (Resolved 2026-12-09: `isValid` now compares the shared key and each agent key with `MessageDigest.isEqual`; the class Javadoc and README document that agents requiring revocation get only per-agent keys; near-match rejection test added. `mvn verify` green.)
- [x] Both endpoints accept any HTTP method; a GET reaches the parser and gets a 400. Return 405 for anything other than POST (Peyton review, 2026-12-07). (Resolved 2026-12-09: both endpoints answer any non-POST method with 405, an empty body, and an `Allow: POST` header before the body is read or parsed; auth still runs first. `mvn verify` green.)
- [x] `CheckInEntry` requires notes non-null, so an entry with no notes gets a 400. Decide whether empty/absent notes should be allowed (a one-tap "in a meeting" reply in item 8 might have none) (Peyton review, 2026-12-07). (Resolved 2026-12-09: decided — notes may be missing or empty; `validateEntry` normalizes a missing or null `notes` wire field to `""` per the HTTP contract, so `CheckInEntry`, `ValidatedEntry`, and the Ollama parse keep their non-null invariants; `acceptsEntryWithoutNotes` added. `mvn verify` green.)
- [x] `PresenceEventsEndpoint.java` is missing a newline at the end of the file (Peyton review, 2026-12-07). (Resolved 2026-12-09: the 36c3112 clock-skew rewrite added the missing trailing newline as a side effect but left an extra blank line; the file now ends with exactly one newline after the final `}`. `mvn verify` green.)
- [x] `StateEndpoint` derives the latest sub-task title last-put-wins over `findAll`; `InMemoryAetherResourceStore.list` sorts by record id, not chronology, so the "latest" title can be stale. `DailySummarizer` picks the max `mappedAt` instead; align `StateEndpoint` or fold into item 12 (found during the item-11 run, 2026-12-08). (Resolved 2026-12-09: mapping fallback now retains the record with the greatest `mappedAt` per sub-task before sorting by id; regression coverage appends an older record after the current one. `mvn verify` green.)
