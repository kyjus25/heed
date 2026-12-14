# ACTIONS — heed

## 2026-12-10 — Force check-in from the menu bar

- Added `PromptCenter.forceCheckIn()`, which creates a normal pending check-in without consulting working hours, presence, idle state, or backend prompt policy. It still uses the existing answer/delivery path and one-pending-prompt rule.
- Added a `Force check-in` button to the empty menu-bar popover.
- Added tests for creation, canned text/timestamp, notification, and refusal to replace an existing prompt.
- Verification: `swift test` green (136 tests).

**Frozen as of 2026-12-14.** New work logs go in comments on the GitHub issue
for that work. This file is kept as history only.

## 2026-12-09 — TODO item 16: offline mode, queue, and Keychain auth (Swift agent)

- `SyncCoordinator` (actor) is now the agent's `EventSending` and
  `PromptAnswering`. While online with an empty queue it sends live; on a
  transient failure, 401, or unreadable key it queues instead (a queued answer
  counts as answered). A non-empty queue forces queueing so nothing overtakes
  older items. 400 on a live answer is thrown (prompt stays pending); 400 on
  live events or a queued item drops it (contract: never retry).
- `OfflineQueue` + `FileQueueStore`: events, entries, replies persisted to
  `~/Library/Application Support/Heed/offline-queue.json` (0600 via temp file
  + atomic rename), ids unique (re-append of a known id is a no-op), ISO-8601
  UTC timestamps, expired items (older than the backend
  `offlineQueueRetentionSeconds`, default 14 days) purged on every submit/flush.
  A damaged queue file is logged and treated as empty.
- Flush runs inside `StatePoller.poll()` on the first successful `/state`
  (`SyncReporting`): events (one batch; whole-batch 400 falls back to per-event
  so one bad event cannot block the rest), then entries, then replies, in
  original order, stopping at the first transient failure. If anything was
  delivered, `/state` is fetched again before deciding on a prompt (a failed
  refresh counts as unreachable rather than prompting off stale policy).
- `OfflinePromptScheduler`: counts active time (presence active, idle below the
  cached threshold, inside the cached working hours/zone, per-tick credit
  capped so sleep is not counted) since the last check-in, using cached
  `promptCadenceSeconds` (default 2700). It prompts with the canned text only
  while `SyncCoordinator.isOffline`. Snooze-15 / in-a-meeting replies hold local
  prompts for their duration (they are only queued while offline); a check-in
  restarts the count. `PromptCenter.onAnswerAccepted` feeds the scheduler.
- Warning: `SyncStatus` (unreachable / 401 / key missing + queued count) ->
  `SyncStatusModel` -> menu-bar triangle icon, tooltip, and popover banner for
  as long as sync is failing. 401 no longer exits the process (that would hide
  the warning): the poller halts, the coordinator keeps queueing, the warning
  stays up.
- Keychain: `KeychainApiKeyProvider` over a `KeychainReading` protocol
  (`SecurityKeychainReader` = `SecItemCopyMatching`; service
  `org.dempsay.heed.agent`, account `api-key`). `FileApiKeyProvider` and its
  tests were removed; there is no plaintext fallback. HTTP-CONTRACT.md line on
  the `~/.config/heed/config.json` fallback was changed to match, and the
  README's agent paragraph likewise (Java is unaffected).
- `HttpPromptAnswerer` now builds `EntryRecord`/`ReplyRecord` (same JSON as
  before) and also serves as the queue's `QueueDelivering`.
- Not done / assumptions: offline away-recovery prompting (not in the AC);
  window bounds / `presenceEventIds` on offline entries are omitted (optional
  in the contract; the service derives windows from events); the real Keychain
  reader and AppKit/SwiftUI glue are not unit-tested.
- Tests added (62): Keychain provider, queue persistence/permissions/retention/
  order/dedupe, coordinator live/queue/flush/failure paths, offline timer and
  gating, working hours, sync status, poller-sync integration. `swift build`
  and `swift test` (134 tests) green. x86_64 slice still needs a smoke test on
  the Intel iMac.

## 2026-12-09 — TODO item 15: prompt UI and policy polling (Swift agent)

- `StatePoller` (actor) polls `GET /state` every 60 s; on failure it backs
  off 60 s → 120 → ... capped at 10 min with ±10% jitter (`PollBackoff`),
  resetting on success. Constants mirror `StateEndpoint` and live in
  `HeedDefaults`. 401 halts polling (main exits 2, like presence).
- Backend config: `AgentConfig` (contract defaults for omitted fields) is
  cached with its `configVersion` in `~/Library/Application Support/Heed/
  config-cache.json` (0600) via `FileConfigStore`; the cached version is sent
  as `X-Heed-Config-Version`. The cached idle threshold seeds the
  `PresenceMonitor` at launch (monitor code unchanged); the poller gates
  prompts on the live threshold.
- `PromptGate`: prompt only for `ask`/`away-recovery`, with the monitor
  `active` and idle time below the configured threshold; unknown policy =
  quiet; missing text falls back to canned prompts.
- `PromptCenter` (main actor) holds one pending prompt until answered;
  failed delivery keeps it pending and shows the error. Answers: check-in
  text → `POST /entries`, snooze-15 / in-a-meeting (15–120 min) →
  `POST /replies`, using the prompt id as entry/reply id so retries dedupe.
  After an answer the poller refreshes `/state`.
- UI glue (not unit-tested; no app launch in tests): `UserNotificationPrompter`
  (quick-reply text field + Snooze 15; degrades to no-op outside an `.app`
  bundle or when permission is denied) and `MenuBarPromptController`
  (NSStatusItem bell/badge + SwiftUI popover). `heed-agent` now runs an
  accessory NSApplication loop.
- Observation, not changed: the Java `/state` does not yet emit
  `configVersion`/`config`; the agent tolerates their absence. The contract
  calls `/state` "not a required polling loop" while `StateEndpoint` documents
  the 60 s poll; the agent follows `StateEndpoint`/PRD §5.3.
- Tests added: gate, poller (config, cache, backoff, run loop, 401), center,
  HTTP state/answer wire, config store. `swift build` and `swift test` (72
  tests) green; `swift build -c release --arch arm64 --arch x86_64`
  produced a universal `heed-agent` (`lipo -info`: x86_64 arm64). The x86_64
  slice still needs a smoke test on the Intel iMac.

## 2026-12-09 — Housekeeping: end-of-file newline in PresenceEventsEndpoint.java

- Peyton review item (2026-12-07): `PresenceEventsEndpoint.java` was
  missing a trailing newline. Tracing history found the premise was
  already half-fixed: the 36c3112 clock-skew rewrite added the missing
  trailing newline but left an extra blank line, so the file ended
  `}\n\n` rather than the canonical `}\n`.
- Removed the one extra trailing byte so the file ends with exactly one
  newline after the final `}` (180 → 179 lines; no other content
  touched).
- Ticked the TODO item with the finding recorded.
- Verification: `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn -q
  verify` green.

## 2026-12-09 — Housekeeping: check-in entries allow missing or empty notes

- Peyton review item (2026-12-07): `CheckInEntry` required notes
  non-null, so an entry with no notes got a 400. Decided with Shawn:
  notes may be missing or empty (a one-tap "in a meeting" reply from
  item 8 might have none). HTTP-CONTRACT.md already stipulated the
  behavior — `notes` is optional and "Missing notes are treated as an
  empty string" — so the code was lagging the contract.
- `CheckInEntriesEndpoint.validateEntry` now normalizes a missing or
  null `notes` wire field to `""` at the boundary, mirroring the
  optional `splits` handling. `CheckInEntry`, `ValidatedEntry`, and
  `OllamaClient.parseReply` keep their non-null invariants; empty
  notes flow through the parse unchanged, so no skip-parse logic was
  added.
- Tests: `acceptsEntryWithoutNotes` — notes omitted entirely and notes
  present but null both store with `notes` `""`. Each entry gets its
  own event window, since a later entry's window spans the events
  after the previous entry's window end.
- Ticked the TODO item; recorded the decision in PRD-update.md.
- Verification: `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn -q
  verify` green — 122 tests, 0 failures, checkstyle clean.

## 2026-12-09 — Housekeeping: 405 for non-POST methods

- Peyton review item (2026-12-07): both endpoints accepted any HTTP
  method, so a GET reached the parser and got a 400.
  `PresenceEventsEndpoint` and `CheckInEntriesEndpoint` now answer any
  method other than POST with 405 before the body is read or parsed.
  Per HTTP-CONTRACT.md the response has an empty body and an
  `Allow: POST` header. The check sits inside each handler, after the
  adapter's 401 auth wrapper, so authentication still runs first;
  POST behavior is unchanged. `POST /replies` (added after the review,
  in TODO item 8) is untouched — the item predates it.
- Tests: `rejectsNonPostMethodWith405` in both endpoint test classes —
  an unauthenticated GET is 401, an authenticated GET is 405 with the
  Allow header and empty body, and nothing is stored.
- Ticked the TODO item.
- Verification: `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn -q
  verify` green — 121 tests, 0 failures.

## 2026-12-09 — Housekeeping: rename Maven coordinates and Java package to heed

- Renamed the project's own coordinates from `org.dempsay.pulse:pulse-check`
  to `org.dempsay.heed:heed` and the Java package from `org.dempsay.pulse`
  to `org.dempsay.heed`: `git mv` of the source and test package
  directories, all 66 package declarations updated, and the pom
  groupId/artifactId changed. Naming follows the ecosystem convention
  (`org.dempsay.<project>`, as in `org.dempsay.agenthub:agent-hub`).
- README updated where the rename made it wrong: the Pieces-table source
  path and the "Note on names" paragraph (jar is now
  `heed-1.1.0-SNAPSHOT.jar`). `HTTP-CONTRACT.md` and the wire format are
  untouched; PRD's historical "working name was Pulse Check" note stays.
- Behavior-preserving: no code edits beyond package declarations, no
  dependency changes. `mvn clean` ran first so the stale `target/`
  output could not leak old-package classes into the jar; `target/` is
  gitignored and not committed.
- Ticked the TODO item.
- Verification: `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn -q
  verify` green — 117 tests, 0 failures, 0 errors; jar contains only
  `org/dempsay/heed/` classes.

## 2026-12-09 — Housekeeping: confirm the dropped tests are covered

- Housekeeping item "Restore the dropped tests: multiple sub-task splits,
  correction-append, and negative split minutes rejected": the three tests
  (`entryCarriesMultipleSubTaskSplits`,
  `correctionAppendsNewEntryReferencingOriginal`,
  `splitsRejectNegativeMinutes`) were lost when 0ff7a3c replaced the
  `InMemoryHeedStores`-based `HeedStoreTest` with the Aether-store version.
- Confirmed the acceptance is already met by the item-6 endpoint tests in
  `CheckInEntriesEndpointTest`: `acceptsEntryWithSplits` (multiple splits
  round-trip through the store), `correctionAppendsNewEntryReferencingOriginal`
  (correction appended referencing the original, original untouched, window
  reused), and the negative-split case in `rejectsMalformedEntry`
  (`minutes: -5` → 400, nothing stored). No test or code changes — the
  acceptance required confirmation and tick only.
- Verification: `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn -q verify`
  green — 117 tests, 0 failures (`CheckInEntriesEndpointTest` 13, 0).
- Ticked the TODO item.

## 2026-12-09 — TODO item 17: README

- Wrote `README.md` in the `exceptional` / `no-carrier` voice: hook
  (time trackers ask what you were doing when you were making
  sandwiches), vibe section, pieces table, build/run, contract
  summary, and status.
- Documented reality, not aspiration: the service has no `main`
  launcher yet (assembled via `HttpAdapter.start(config)` +
  `createContext` per endpoint; snippet verified against
  `HttpAdapterTest`), the Maven coordinates/package still say
  `pulse-check` / `org.dempsay.pulse` with the rename noted as a
  pending TODO, and the agent reads its key from
  `~/.config/heed/config.json` (Keychain is item 16).
- HTTP summary points at `HTTP-CONTRACT.md` as the source of truth;
  endpoints, auth header, policy values, and retry semantics taken
  from the contract and the endpoint sources.
- Ticked TODO item 17.
- Verification: `mvn install` green (BUILD SUCCESS, coverage checks
  met). Docs-only change; no Java edits.

## 2026-12-08 — TODO item 18: derive check-in window from stored presence events

- `CheckInEntriesEndpoint` no longer takes the presence window from the
  wire (PRD §5.3, Shawn decision 2026-12-08): `windowStart`/`windowEnd`
  were removed from `EntryWire`, so an agent-reported bound is now an
  unknown field that fails parsing with 400.
- The service derives the window from stored presence events (FR-3):
  a plain entry's window spans events after the latest window end any
  stored entry covers, up to the entry's own timestamp; with no
  covering events the entry is rejected with 400 (the agent flushes
  events before checking in). A `correctsId` entry reuses the
  original's already-derived window; an unknown correction target is
  rejected with 400. Store read failures are 500.
- The clock-skew guard remains a sanity check on the entry timestamp
  (beyond `now + maxClockSkew` → 400). Events are skew-guarded when
  appended by `PresenceEventsEndpoint`, so the derivation never sees a
  future-dated event and no event-level check was added.
- Tests: reworked `CheckInEntriesEndpointTest` — seeded event stores
  per test, wire bounds stripped from all bodies, new
  `derivesWindowFromStoredEvents` and `rejectsEntryWithoutCoveringEvents`
  cases, agent-reported bounds rejected in `rejectsMalformedEntry`,
  skew test now covers beyond-limit 400 and within-tolerance 200.
- Verification: `mvn test` green (117 tests, 0 failures).

## 2026-12-08 — TODO item 14: presence sensing and event emission (Swift agent)

- Created the SwiftPM package under `agent/` (library `HeedAgent`,
  executable `heed-agent`, tests `HeedAgentTests`; swift-tools 6.0,
  macOS 14+, Swift 6 language mode, no third-party deps) per PRD §7.
- Wire types per HTTP-CONTRACT.md: `PresenceEventType`
  (`active`/`idle`/`locked`/`woke`), `PresenceEvent` (uuid `id`, type,
  ISO-8601 UTC `timestamp` via `HeedISO8601`, `zone` = the Mac's IANA
  system zone — contract line 21, not "Z"), and `EventsResult`
  (accepted/duplicates id arrays; rejected items with index, optional
  id, reason).
- Sensing: `SystemIdleTimeProvider` takes the min of keyDown and
  mouseMoved `secondsSinceLastEventType` under `.combinedSessionState`
  (min = most recent activity) via `CGEventSource` — no Accessibility
  permission. `SystemPresenceObserver` bridges screen lock/unlock
  (distributed `com_apple_screenlock_*` notices) and sleep/wake
  (NSWorkspace notifications).
- `PresenceMonitor` actor holds the state machine (active/idle/locked):
  `.start` emits a current-state anchor; `.tick` emits idle past the
  threshold and active on return, skipping while locked; lock emits
  `locked` (deduped); unlock emits active/idle per idle time; wake
  emits `woke` (stays locked if locked); sleep is log-only (no wire
  type). 401 halts sync per contract; other failures are logged and
  sensing continues. Offline queuing is item 16, so delivery is
  immediate with no buffering.
- Delivery: `EventSending` protocol + `HttpEventSender` (URLSession,
  `X-Heed-Api-Key`, JSON array body, 10s timeout) and
  `FileApiKeyProvider` reading `~/.config/heed/config.json` (Keychain
  is item 16). The committed Java `/events` endpoint currently returns
  an empty 200 body, so the sender treats an empty 200 as success
  without per-item detail. Defaults in `HeedDefaults`: base URL
  `http://10.6.66.221:18765`, idle threshold 900s, tick 30s.
- Tests (31, all green): wire encoding/decoding against the contract
  example, monitor state machine with fake idle provider and recording
  fake sender, HTTP sender over a `URLProtocol` stub (header, body,
  401/400/5xx classification), and API-key file provider cases.
- Verification: `swift build` and `swift test` in `agent/` green with
  no warnings. Checked off TODO item 14; committing only this item's
  files (`agent/**`, `.gitignore`, `TODO.md`, `ACTIONS.md`).

## 2026-12-08 — TODO item 13: presence-event retention/archiving (FR-15)

- Added `retire(String id)` to the `PresenceEventStore` port and
  `AetherPresenceEventStore` (read-then-delete via Aether; retiring an
  unknown id is a failure) — the one delete path on the port, and the
  one carve-out from append-only, existing solely for archiving.
- Added the `PresenceEventArchiver` job: one pass retires every event
  strictly older than the retention window (cutoff = `now − retention`),
  per-event retire failures never abort the pass, a pass is idempotent,
  and it returns the count retired. Retention is a constructor parameter
  (`Duration` + `Clock`) — no composition root exists yet to hang config
  on.
- Tests: new `PresenceEventArchiverTest` — aged events retired while
  in-window events stay; entries and mappings remain intact and
  queryable after a pass; the AC growth case across three passes (aged
  events retire pass after pass, appends keep working, the store
  plateaus within the window). `HeedStoreTest` gained a retire case
  (retired event returns, is gone, unknown id fails).
- Verification: `mvn install` green on the default JDK (tests,
  checkstyle, jacoco all pass). `mvn -DskipDocker site` green on JDK
  21; on the default JDK 26 it fails inside PMD 7.0.0 ("Unsupported
  class file major version 70"), and `site:stage` fails on the missing
  `distributionManagement` — both reproduce identically on a clean
  HEAD, so they are pre-existing environment/config gaps, not
  actioned here. Flagged to Shawn.
- Interpretations recorded in PRD-update.md (time-based retention as
  the proxy for "rolled into entries", retire as the FR-6 carve-out,
  retention as a job parameter, trigger deferred). Checked off TODO
  item 13.
- Committed only this item's files: a concurrent session has
  in-progress edits in the shared working tree
  (`StateEndpoint`, `DailySummarizer`, `JiraSubTaskCatalog`) that were
  left untouched and unstaged.

## 2026-12-08 — TODO item 19: read-only Jira sub-task catalog (SubTaskCatalog port)

- Added `SubTask` (id, title) as a top-level record and the
  `SubTaskCatalog` port (`findAll()` → `ExceptionalResponse<List<SubTask>>`)
  hiding the SP sub-task source (PRD 4 read-only mapping).
- Added `JiraSubTaskCatalog`: the production read-only client — a GET of
  the sub-task search (`project = SP AND issuetype = "Sub-task" AND
  statusCategory != Done`, fields `key,summary`) via the JDK HttpClient
  plus jackson-databind, mirroring `OllamaClient`. No new Maven
  dependency. Credentials come from `HEED_JIRA_BASE_URL`,
  `HEED_JIRA_USER`, `HEED_JIRA_API_TOKEN` via `fromEnvironment()` (or an
  explicit constructor for wiring/tests) — never committed. It never
  writes to Jira; a non-200 fails the read; 5s default timeout.
- Added `FakeSubTaskCatalog` (test-only, seedable, fail mode) so the
  daily job and `/state` are exercised without Jira ever being reachable.
- Wired `DailySummarizer`: the constructor takes the catalog; each pass
  chains `catalog.findAll()` and titles mapped splits from the catalog
  (mapping history still supplies the retry-dedup keys). A catalog read
  failure fails the whole pass with nothing written, retried next run.
- Wired `StateEndpoint`: reads the catalog instead of deriving sub-tasks
  from mapping history; a read failure answers 500; `openSubTasks` is
  sorted by id for a stable response. `StateEndpoint.SubTaskWire` is
  removed in favor of top-level `SubTask` (JSON shape unchanged).
- Tests: new `JiraSubTaskCatalogTest` (local HttpServer stub asserts
  parse, GET method, Basic auth header, and failure on non-200 — no
  Jira reachability), new `FakeSubTaskCatalogTest` (seed → findAll,
  fail → wasError), new daily-job case (catalog failure fails the pass
  without writes), new `/state` cases (sub-tasks come from the catalog;
  catalog failure answers 500); existing suites rewired to the catalog.
  All 100 tests green (`mvn -q verify`).
- Interpretations recorded in PRD-update.md (env-only credentials, JQL
  choice, failure semantics). The housekeeping TODO about
  `StateEndpoint`'s stale-title divergence is superseded — not actioned
  separately.
- Checked off TODO item 19; committing only this item's files (SubTask,
  SubTaskCatalog, JiraSubTaskCatalog, FakeSubTaskCatalog, the two new
  test classes, DailySummarizer, StateEndpoint, and the three rewired
  test suites) plus TODO/PRD-update/ACTIONS. Not pushed.

## 2026-12-08 — TODO item 11: daily summarization and sub-task mapping (FR-11)

- Added `DailySummary` (id, day, summarizedAt) behind `DailySummaryStore` /
  `AetherDailySummaryStore`: the append-only per-day watermark — the only
  trace of a summarized day (empty days included) and what a catch-up run
  reads to know which days are owed.
- Added `UnmatchedPost` (id, day, entryIds, createdAt) behind
  `UnmatchedPostStore` / `AetherUnmatchedPostStore`: the no-carrier post
  batching a day's unmatched work into one record per day (entry ids only;
  no carrier client exists, so no outbound call).
- Added `DailySummarizer`: one catch-up pass summarizes every owed day —
  from the day after the latest watermark (or the day of the oldest entry
  when bootstrapping) through yesterday in the working-hours zone — mapping
  each entry's splits to the latest known sub-task title from the mapping
  history (PRD 4 read-only; no SP client yet) and batching entries with no
  splits or unknown sub-task ids into the day's one post. A day is
  watermarked only when every one of its records appended, so a failed day
  is retried without duplicating; (entryId, subTaskId) dedup keys make
  retries idempotent. Today is never summarized.
- Wired the trigger into `PresenceEventsEndpoint`: after a successful
  persist, a batch containing an ACTIVE event runs the idempotent
  summarizer; the result is discarded, so a summarization failure never
  breaks event ingestion (200 either way).
- Tests: new `DailySummarizerTest` (5 cases — catch-up including empty
  days, sub-task id + title snapshotted at mapping time, one-post-per-day
  batching, today never summarized, no entries is a no-op) plus a new
  `PresenceEventsEndpointTest` case (idle-only batch does not trigger; an
  active batch watermarks the previous day). All 93 tests green
  (`mvn -q verify`).
- Found while working: `InMemoryAetherResourceStore.list` sorts by record
  id, not chronology, so `StateEndpoint`'s last-put-wins "latest title"
  can be stale; `DailySummarizer` picks the max `mappedAt` instead. Logged
  as a TODO housekeeping item, not fixed here.
- Checked off TODO item 11; committing only this item's files
  (DailySummary, DailySummaryStore, AetherDailySummaryStore, UnmatchedPost,
  UnmatchedPostStore, AetherUnmatchedPostStore, DailySummarizer,
  DailySummarizerTest, PresenceEventsEndpoint, PresenceEventsEndpointTest,
  TODO.md, ACTIONS.md, PRD-update.md).

## 2026-12-08 — TODO item 10: re-parse sweep (FR-4, FR-6)

- Added `StructuredRecord` (entryId, structured JSON text, parsedAt): an
  append-only record of one re-parsed entry, keyed by the entry id so an
  entry is structured at most once. The sweep never edits the originals —
  the FR-6 pattern applied to re-parse results.
- Added `StructuredRecordStore` port (`append`, `findAll` only — no
  update/delete path exists by design) and `AetherStructuredRecordStore`
  mirroring the other Aether adapters.
- Added `ReparseSweep`: finds entries stored `parsed: false` without a
  structured record, re-attempts `OllamaClient.parseReply`, and appends a
  `StructuredRecord` on success. Per-entry parse/append failures never
  abort the sweep — the entry stays raw for the next sweep, nothing is
  discarded. Repeated sweeps are idempotent: an entry with a structured
  record is skipped even though the original stays `parsed: false`
  forever. Returns the count structured by the sweep.
- Trigger decision (recorded in PRD-update.md): the PRD trigger is "once
  Ollama is back" and the `Scheduler` is pure computation by design, so
  the sweep lands as a standalone component with a `sweep()` method;
  wiring the recovery trigger into the job loop is item 11+. No new HTTP
  endpoint — the PRD 5.3 contract is unchanged.
- Tests: new `ReparseSweepTest` (5 cases against the in-memory Aether
  store + `StubOllama`: healthy sweep appends a structured record
  referencing the original and leaves the original untouched; parsed
  entries skipped; still-failing entry stays raw; still-failing entry
  retried and structured by a later sweep after recovery; second sweep
  idempotent). All 87 tests green (`mvn -q verify`).
- Checked off TODO item 10; committing only this item's files
  (StructuredRecord, StructuredRecordStore, AetherStructuredRecordStore,
  ReparseSweep, ReparseSweepTest, TODO.md, ACTIONS.md, PRD-update.md).

## 2026-12-08 — TODO item 9: Ollama prompt phrasing and reply parsing (FR-4, FR-5)

- New `OllamaClient`: POSTs `{ollamaUrl}/api/chat` (non-streaming) with a
  short connect + request timeout (`DEFAULT_TIMEOUT` 3 s).
  `phrasePrompt(policy, subTaskTitles, awayWindow)` never fails — a down,
  slow, or degraded Ollama falls back to a canned prompt internally, so a
  slow model never delays or suppresses a prompt. `parseReply(notes)`
  succeeds only when the reply is a single JSON object; it fails on
  down/slow/degraded/non-JSON so the caller stores the raw text with
  `parsed: false` and never drops the entry.
- `CheckInEntry` gained a 9th (last) component `parsed`; all three
  construction sites updated explicitly. `EntryWire` stays at 8 fields —
  `parsed` is service-side only and never rides the wire (Jackson still
  rejects unknown wire fields with 400).
- `CheckInEntriesEndpoint` gained an `OllamaClient` argument: validate →
  skew guard → id dedup → Ollama parse (never drops) → append. Skew and
  dedup run before the Ollama call, so a down Ollama cannot change the
  400/dedup semantics; entries are accepted while Ollama is down
  (FR-4, FR-5).
- `StateEndpoint` gained an `OllamaClient` argument; `StateWire` gained a
  `prompt` field (NON_NULL) — phrased via Ollama when the policy is ask or
  away-recovery, omitted when quiet. Phrasing runs per poll when a prompt
  is due (POLL_INTERVAL 60 s, bounded by the timeout).
- Tests: new `StubOllama` fake HTTP server (healthy/degraded/slow/down on
  an ephemeral port); new `OllamaClientTest` (9 cases: phrasing across all
  four modes incl. the canned away-window prompt, parsing succeeds only
  when healthy); `CheckInEntriesEndpointTest` +3 (healthy → parsed,
  degraded → raw text with `parsed: false`, down → accepted with
  `parsed: false`); `StateEndpointTest` asserts the phrased prompt is
  present for ask/away-recovery and absent for quiet. All 82 tests green
  (`mvn -q verify`).
- Item 9 persists no separate structured-record store — the re-parse sweep
  (item 10) decides where structured records live without altering the
  append-only originals (recorded in PRD-update.md).

## 2026-12-08 — TODO item 8: away-recovery flow (FR-2)

- `Scheduler.decision(studioNow, events, entries, replies)` now returns a
  top-level `Decision(policy, awayWindow)` record; `awayWindow` is non-null
  only for AWAY_RECOVERY (enforced by the record's constructor). The old
  `policy(...)` method delegates with no replies, so existing call sites are
  unchanged.
- Away window exposure: `StateWire` gained `@JsonInclude(NON_NULL)` and an
  `awayWindow` field (`AwayWindowWire(start, end)`, ISO strings) present only
  when the policy is away-recovery; `StateEndpoint` reads the reply store and
  calls `decision()`.
- Input lull: `HeedConfig` gained a trailing `inputLull` component
  (`DEFAULT_INPUT_LULL` 5 s, non-negative validated), and `Scheduler` takes
  it as a constructor argument. A due ASK or AWAY_RECOVERY prompt is held
  (quiet) while the latest observed event is within the lull of
  `studioNow`, so prompts never land mid-sentence; released once the lull
  passes without typing.
- One-tap replies (FR-2): new `ReplyKind` (SNOOZE_15 / IN_A_MEETING with
  wire values `snooze-15` / `in-a-meeting`), `PromptReply` record
  (id/kind/timestamp/zone), `PromptReplyStore` port,
  `AetherPromptReplyStore`, and `PromptRepliesEndpoint` for
  `POST /replies` mirroring the check-in endpoint: API-key 401, bad kind or
  timestamp or zone → 400, clock-skew guard → 400, known id → silent 200,
  append failure → 500.
- Snooze semantics: `snooze-15` suppresses ALL prompts — including
  away-recovery — for `Scheduler.SNOOZE` (15 min) from the reply timestamp;
  replies dated after `studioNow` are ignored until the clock reaches them.
- In-a-meeting semantics (ASSUMPTION, option (a) — the fork was never
  answered, recorded in PRD-update.md): an `in-a-meeting` reply holds
  scheduled ASK prompts until a check-in entry is posted at/after the reply
  timestamp; away-recovery is NOT suppressed (highest-value prompt).
- Policy evaluation order in `decision()`: no events → quiet; latest
  IDLE/LOCKED → quiet; snoozed → quiet; away-recovery due (lull-held →
  quiet) → away-recovery with window; in-meeting hold → quiet; outside
  working hours → quiet; cadence < 45 min → quiet; else ASK (lull-held →
  quiet).
- Tests: new `PromptRepliesEndpointTest` (6 cases: snooze/meeting happy
  paths, 401 without key, malformed bodies, dedup, skew); `SchedulerTest`
  grew to 28 (away window present/absent on decision, lull hold/release for
  ASK and AWAY_RECOVERY, snooze suppresses all incl. away-recovery, meeting
  hold/release, meeting does not hold away-recovery, future-dated replies
  ignored); `StateEndpointTest` gained awayWindow-present/omitted wire
  cases; `HeedStoreTest` gained a reply-store round-trip;
  `HttpAdapterTest` gained `rejectsNegativeInputLull`. All 69 tests green
  (`mvn -q verify`).
- TODO line 61 (notes nullability) stays open: `PromptReply` has no notes
  field, so a one-tap reply never hits the non-null notes rule — the
  original question (whether empty/absent notes should be allowed on
  entries) is untouched.

## 2026-12-07 — TODO item 7: scheduler and prompt policy

- Added `PromptPolicy` (ASK/QUIET/AWAY_RECOVERY with lowercase
  hyphenated `wire()` values) and `Scheduler`: pure policy computation
  (PRD 5.2, FR-1, FR-2, FR-8, FR-9). Order of evaluation: no events or
  latest IDLE/LOCKED → quiet; return from away → away-recovery; outside
  working hours → quiet; else cadence of 45 min active presence since
  the last check-in → ask or quiet.
- Cadence counts active presence on the event timeline, not wall clock:
  ACTIVE intervals are clipped to `[since, studioNow]`, so an interval
  straddling the last check-in still counts after clipping (an early
  draft skipped whole intervals starting before `since` — caught while
  writing `clipsActiveIntervalStraddlingCheckIn` and fixed with the
  `activeSlice` helper). `since` is the latest check-in timestamp, else
  the first observed event.
- Away recovery (FR-2): an ACTIVE or WOKE event after a LOCKED gap of
  more than 30 min, not covered by a check-in at or after the return,
  yields away-recovery. It is an active-machine prompt, so it applies at
  any hour including weekends (FR-9). The away threshold is strict:
  exactly 30 min does not trigger it.
- Working hours: window start inclusive, end exclusive; weekends skipped
  per the configured days set.
- Added `StateEndpoint`: `GET /state` (PRD 5.2, 5.3) returning
  `{"policy": ..., "subTasks": [{"id", "title"}]}`. Open sub-tasks come
  from mapping-record snapshots — deduped by sub-task id with the latest
  snapshot winning, sorted by id (FR-7). A store read failure answers
  500. Documents the agent poll contract: `POLL_INTERVAL` 60 s, backoff
  from 60 s doubling to `BACKOFF_MAX` 10 min while unreachable.
- Assumptions (non-interactive run): away = LOCKED events; sub-tasks
  derived from `MappingRecordStore.findAll()` only — no SP/Jira client
  until items 11–12; the full away-recovery flow (input lull, one-tap
  replies) is item 8, so item 7 only needs the policy outcome; endpoint
  registration lives in tests since there is no Main class yet; the
  store-failure-500 path is not endpoint-tested (not in the agreed test
  list and hard to exercise without try/finally).
- Added `SchedulerTest` (18 tests: each policy outcome, cadence
  boundary 45 vs 44 min, active-only counting, clipping at the
  check-in, cadence reset, away-recovery on ACTIVE and WOKE returns,
  exact-threshold gap, check-in covering the away window, any-hour
  weekend away-recovery, working-hours boundaries 08:00 inclusive /
  17:00 exclusive, Saturday skip, out-of-order events) and
  `StateEndpointTest` (3 tests: JSON contract with sub-tasks sorted by
  id, latest snapshot wins for a repeated sub-task id, 401 without a
  valid key).
- `mvn -q verify`: green — 47 tests, 0 failures; checkstyle passes.
- Checked off TODO item 7; committing only this item's files
  (PromptPolicy, Scheduler, StateEndpoint, SchedulerTest,
  StateEndpointTest, TODO.md, ACTIONS.md).

## 2026-12-07 — TODO item 6: check-in entries endpoint

- Added `CheckInEntriesEndpoint`: `POST /entries` handler for a single
  check-in record (PRD 5.3), modeled on `PresenceEventsEndpoint`. Parses
  the JSON body with Jackson into a string-typed wire record
  (`EntryWire`/`SplitWire`) so a bad id/timestamp/zone/minutes fails
  parsing (400) instead of binding half-converted.
- Elapsed contract (FR-3): there is no elapsed field on the wire — the
  endpoint stores the presence window and elapsed derives from it
  (`Duration.between(windowStart, windowEnd)`); Jackson's unknown-field
  rejection means a posted `elapsedMinutes` fails with 400. Window
  bounds are validated through the existing `PresenceWindow` constructor
  (end ≥ start).
- Splits (FR-14): `splits` is optional; absent means an empty list, so
  entries with no sub-task mapping are accepted (FR-11). Negative
  minutes are rejected by the `SubTaskSplit` constructor (400).
- Corrections (FR-6): a posted `correctsId` is stored on the new entry;
  the original is never edited — the append-only port has no update path.
- Dedup (FR-12): the entry id is looked up via `findById` before append;
  a known id is a silent no-op so offline flushes never double-count.
  Auth (401) is inherited from `HttpAdapter.createContext`.
- Bug caught by the tests on the first run: the dedup guard was written
  `known.response().isEmpty() || append(...)`, which short-circuits to
  true exactly when the id is unknown — nothing was ever appended. Fixed
  to an explicit known-id no-op before appending.
- Added `CheckInEntriesEndpointTest` (6 tests, real HttpClient over
  loopback against the in-memory Aether store): split entry with derived
  elapsed, entry without splits, correction append leaving the original
  intact, replay-twice dedup, 401 without a valid key, and 400 on
  malformed input including a user-supplied elapsed field.
- `mvn -q verify`: green — 26 tests, 0 failures; checkstyle passes.
- Checked off TODO item 6; committing only this item's files
  (CheckInEntriesEndpoint, CheckInEntriesEndpointTest, TODO.md,
  ACTIONS.md).

## 2026-12-07 — TODO item 3: domain model and store ports

- Finished the item-3 implementation (files were already drafted; this pass
  reviewed them for correctness/style and closed the item).
- Models (immutable records, compact-constructor validation):
  - `PresenceEvent` (agent-generated id, type, UTC instant, zone) +
    `PresenceEventType` enum (ACTIVE/IDLE/LOCKED/WOKE) — FR-12 dedup id.
  - `CheckInEntry` (id, timestamp, zone, notes, presence window,
    `List<SubTaskSplit>` splits defensively copied, nullable `correctsId`
    for corrections) — FR-3/FR-6/FR-14.
  - `SubTaskSplit` (subTaskId + `Duration` minutes, rejects negative).
  - `MappingRecord` (id, entryId, snapshotted subTaskId/subTaskTitle,
    mappedAt) — separate append-only records, never entry edits.
- Store ports `PresenceEventStore`, `CheckInEntryStore`,
  `MappingRecordStore`: append + read (`findAll`, plus `findById` /
  `findByEntryId`) only — no update/delete path exists by design (FR-6).
- Tests: `InMemoryHeedStores` (in-memory adapters for the ports) and
  `HeedStoreTest` — 5 tests covering append/find order, multiple splits,
  correction-append referencing the original, mapping snapshot fields,
  negative-minutes rejection (FR-6, FR-10, FR-14).
- Style fix applied: `assertEquals(null, ...)` → `assertNull` in
  `HeedStoreTest.correctionAppendsNewEntryReferencingOriginal`.
- `mvn -q verify`: green. Checked off TODO item 3; committed source,
  TODO.md, and this log (target/ noise left alone per Housekeeping).

## 2026-12-07 — TODO item 2: service skeleton, config, and LAN bind

- Explored the baseline: empty src tree, PRD.md v0.2, TODO.md, pom.xml
  (exceptional 1.1.0-SNAPSHOT + jackson-databind), parent maven-parent
  1.1.0-SNAPSHOT.
- Read the java-guidance / maven-guidance skill files, the parent POM build
  rules (checkstyle at `validate` with `~/.m2/21/dempsay.org.xml`, warnings
  fail the build; `junit-support` profile gated on
  `src/test/resources/.junit`; jacoco min coverage is 0.0), and the
  Exceptional API surface (javap on the installed jar).
- Verified empirically: the JDK `HttpServer` dispatcher thread is
  non-daemon — the JVM stays alive after `main` returns once a server is
  started. Matters for the later entry-point item (needs a latch or
  equivalent).
- Created `src/test/resources/.junit` marker to activate the parent's
  JUnit 4 profile — no pom change, no new dependencies.
- Added `org.dempsay.pulse.WorkingHours`: record (days/start/end/zone,
  defensive `Set.copyOf`) with `defaults()` = Mon–Fri 08:00–17:00
  `America/Chicago` (FR-8).
- Added `org.dempsay.pulse.HeedConfig`: record (bindAddress, port,
  workingHours, ollamaUrl, apiKey, idleThreshold). Canonical constructor
  rejects wildcard bind addresses (`isAnyLocalAddress()`) so the listener
  is never 0.0.0.0, and null-checks the reference components. Constants
  `DEFAULT_OLLAMA_URL` (PRD §5.2) and `DEFAULT_IDLE_THRESHOLD` (FR-1,
  15 min). Bind address and API key have no defaults by design.
- Added `org.dempsay.pulse.HttpAdapter`: thin adapter over
  `com.sun.net.httpserver.HttpServer`, mirroring the agent-hub
  `HttpAdapter` pattern but thinner (no routing yet — later items).
  `start(config)` via `ExceptionalSupplier` (no try/catch), `address()`
  for the bound address, `close()` via `stop(0)`; `AutoCloseable`.
- Added `HttpAdapterTest`: starts on the configured address (loopback,
  asserted not wildcard), clean stop proven by rebinding the same
  address after `close()`; wildcard bind address rejected with
  `IllegalArgumentException`.
- `mvn -q verify`: green — 2 tests, 0 failures.
- Ran the §7a checkpoint review. Note: `code-review repo` exits 1
  silently in the installed jar version (fails after Ingest regardless of
  rulesDir); `code-review diff` works and was used. Verdict:
  APPROVE_WITH_NITS, health 9/10, no correctness/exception/javadoc
  findings.
  - Fixed: import ordering in `HttpAdapter.java` and `HttpAdapterTest.java`
    (rules §3: `java.*` first, then third-party, then project-internal).
  - Rejected with grounds: "record components not declared final" — Java
    forbids modifiers on record components (verified with javac:
    "record components cannot have modifiers"); record fields are
    implicitly final. "Test locals not final" — incorrect; all test
    locals are already `final`.
- Re-ran `mvn -q verify` after the fixes: green.
- Checked off TODO item 2; added a Housekeeping item for the tracked
  `target/` artifacts (41 files, seen by the review's general agent).
- Committed source, TODO.md, and this log (target/ noise left alone).

## TODO item 4 — API auth and clock handling (2026-12-07)

- Added `maxClockSkew` component to `HeedConfig` with
  `DEFAULT_MAX_CLOCK_SKEW` (5 min, PRD §5.3); compact constructor
  null-checks and rejects negative skew. Updated the two existing test
  constructions in `HttpAdapterTest`; added `rejectsNegativeClockSkew`.
- Added `org.dempsay.pulse.ApiKeys`: header constant `X-Heed-Api-Key`,
  shared key plus per-agent keys in a `ConcurrentHashMap`; `isValid`
  accepts shared or any current agent key; `issueAgentKey` /
  `revokeAgentKey` support individual revocation without disturbing
  other agents or the shared key.
- Added `org.dempsay.pulse.PresenceWindow`: record of start/end
  instants (end ≥ start enforced); static `derive(events, studioNow,
  maxClockSkew)` takes the earliest/latest event timestamp and applies
  the clock-skew guard — an event after `studioNow + maxClockSkew` is
  rejected with `IllegalArgumentException` rather than clamped (PRD
  §5.3: agent and Studio clocks are independent; only future deviation
  beyond tolerance is skew, past events are trusted as reported).
- Extended `HttpAdapter`: seeds `ApiKeys` from `config.apiKey()`,
  exposes `apiKeys()`, and adds `createContext(path, handler)` which
  wraps handlers with the 401 check (missing or wrong key →
  `sendResponseHeaders(401, -1)`); no try/catch (HttpHandler declares
  IOException, lambda propagates it).
- Added `ApiKeysTest` (2 tests) and `PresenceWindowTest` (5 tests:
  normal derive, over-tolerance skew rejected, within-tolerance
  trusted, empty events rejected, end-before-start rejected);
  extended `HttpAdapterTest` with `contextRequiresApiKey` and
  `revokedAgentKeyIsRejected` driving a real `java.net.http.HttpClient`
  against the live server (3 → 5 tests).
- Note: this session was forked; the original session committed the
  item-3 follow-up (`0ff7a3c`, real Aether store ports + memory-store
  tests) which added the Aether deps to the pom, so the full build
  compiles again.
- `mvn verify`: green — 15 tests, 0 failures (ApiKeysTest,
  HeedStoreTest, HttpAdapterTest, PresenceWindowTest); checkstyle and
  jacoco checks pass.
- Checked off TODO item 4; committed only this item's files
  (HeedConfig, HttpAdapter, ApiKeys, PresenceWindow, HttpAdapterTest,
  ApiKeysTest, PresenceWindowTest, TODO.md, ACTIONS.md).

## 2026-12-07 — TODO item 5: presence events endpoint

- Added `PresenceEventsEndpoint`: `POST /events` handler for batched
  presence transitions (FR-9, FR-12). Parses the JSON batch with
  Jackson into a string-typed wire record (`PresenceEventWire`) so a
  bad id/type/timestamp/zone fails parsing (400) instead of binding
  half-converted; type is matched case-insensitively against
  `PresenceEventType`. Persists through the `PresenceEventStore` port;
  any store failure answers 500, success answers 200 with no body.
- Dedup: each event is looked up by its agent-generated id before
  append; a known id is a silent no-op so offline retries never
  double-count. No working-hours gating anywhere — events are accepted
  all day (FR-9). Auth (401) is inherited from
  `HttpAdapter.createContext`.
- Extended the `PresenceEventStore` port with `findById` (mirrors
  `CheckInEntryStore.findById`; empty list for a missing id) and
  implemented it in `AetherPresenceEventStore` with the same
  filtered-list pattern.
- Added `PresenceEventsEndpointTest` (5 tests, real HttpClient over
  loopback against the in-memory Aether store): batch acceptance,
  replay-twice dedup (store holds 3, not 6), weekend/all-day
  acceptance, 401 without a valid key, 400 on malformed batch with
  nothing stored.
- `mvn -q verify`: green — 20 tests, 0 failures; checkstyle passes
  (including the empty wire-record body).
- Checked off TODO item 5; committing only this item's files
  (PresenceEventsEndpoint, PresenceEventsEndpointTest,
  PresenceEventStore, AetherPresenceEventStore, TODO.md, ACTIONS.md).

## TODO item 12 — weekly rollup (GET /week + Markdown artifact)

- Added `WeeklyReport`: the rollup record — week window (Mon-Sun in
  the working-hours zone), planned sub-tasks with recorded time
  (title prefers the mapping-record snapshot so history does not
  drift, FR-7), and unplanned minutes.
- Added `Redaction`: the review/redact port the Markdown pitch
  artifact must pass before it leaves the machine (FR-7); a failing
  review blocks the artifact — nothing is handed off.
- Added `WeeklyRollup`: chains the entry, mapping, and catalog reads
  via `ExceptionalResponse.chain`; maps the week's entries to
  sub-tasks via the catalog; unplanned time is the elapsed minutes of
  entries with no splits plus minutes of splits naming a sub-task
  outside the catalog; `markdown(Redaction)` renders the pitch
  artifact and gates it through redaction.
- Added `WeekEndpoint` (`GET /week`): JSON wire record mirroring
  `StateEndpoint` (Jackson, NON_NULL, component order = field order);
  store or catalog failure answers 500; 401 auth inherited from
  `HttpAdapter.createContext`.
- Added `WeeklyRollupTest` (4 tests: planned-vs-recorded with
  snapshot titles, unplanned time incl. previous-week exclusion and
  outside-catalog splits, redaction gate pass/block, catalog failure)
  and `WeekEndpointTest` (3 tests: JSON contract, 401 without a
  valid key, 500 on catalog failure) over InMemoryAetherResourceStore
  and FakeSubTaskCatalog with a fixed mid-week clock.
- `mvn -q verify`: green — full suite passes, checkstyle clean.
- Checked off TODO item 12; committing only this item's files
  (WeeklyReport, Redaction, WeeklyRollup, WeekEndpoint,
  WeeklyRollupTest, WeekEndpointTest, TODO.md, ACTIONS.md).

## Housekeeping — Aether*Store.findById O(n) lookup (2026-12-09)

- Investigated the Aether API surface via javap and extracted
  sources (`/tmp/aether-src`): `AetherResourceStore.read(onError,
  principal, id)` returns `ExceptionalResponse<AetherPersisted<T>>`
  and a missing id fails with `AetherFailure.NotFound`, delivered
  to the listener as an `AetherException`. Aether HAS a true
  get-by-id, so this is the primary path, not the item-13 fallback.
- Rewrote `findById` in all three stores (`AetherPresenceEventStore`,
  `AetherCheckInEntryStore`, `AetherPromptReplyStore`) from
  list-then-filter to `store.read` with a capturing listener
  (`AtomicReference<Exception>`): known id -> success with a
  one-element list; NotFound -> success with an empty list (port
  contract); any other failure -> failure response.
- Verified behavior is unchanged under the `CheckingAetherResourceStore`
  wiring (denied read -> NotFound -> empty; denied list -> empty) and
  that no caller can pass a null id (domain records enforce non-null;
  `correctsId()` is guarded by `Objects.nonNull`).
- Added `findByIdPropagatesBackingStoreFailures` to `HeedStoreTest`
  with a `FailingReadStore` (reads always fail) covering all three
  stores; known-id and missing-id cases are already covered by the
  existing assertions.
- `mvn -q verify`: green — full suite passes, checkstyle clean.
- Checked off the TODO housekeeping item; committing only this
  item's files (three stores, HeedStoreTest, TODO.md, ACTIONS.md).

## Housekeeping — Dedup check-then-append concurrency assumption (2026-12-09)

- Verified the Aether port contract: `create(onError, principal,
  resource, preferredId)` conflicts when the id already exists. Both
  store implementations enforce it (`InMemoryAetherResourceStore` via
  `putIfAbsent`, `FileSystemAetherResourceStore` via an exists check
  under its lock), and every `Aether*Store.append` uses that
  preferred-id variant, so a duplicate append fails with a Conflict
  rather than persisting twice.
- Confirmed `HttpAdapter` never calls `setExecutor`, so HttpServer
  keeps its default single-thread dispatcher and sequential retries
  take the silent no-op 200 path.
- Commented all three dedup sites (`PresenceEventsEndpoint.persist`,
  `CheckInEntriesEndpoint.handle`, `PromptRepliesEndpoint.persist`):
  the check-then-append is not atomic; the single-thread executor
  keeps retries sequential, but even a racing duplicate cannot
  double-count because Aether create rejects an existing preferred id
  with a Conflict (the losing append answers 500). Comments only — no
  behavior change.
- `mvn -q verify`: green — full suite passes, checkstyle clean.
- Checked off the dedup housekeeping TODO item; committing only this
  item's files (PresenceEventsEndpoint, CheckInEntriesEndpoint,
  PromptRepliesEndpoint, TODO.md, ACTIONS.md).

## Housekeeping — ApiKeys constant-time comparison and shared-key revocation documentation (2026-12-09)

- `ApiKeys.isValid` compared keys with `String.equals` /
  `ConcurrentHashMap.containsValue`, which short-circuit on the first
  differing byte. Both comparisons now go through
  `MessageDigest.isEqual` on UTF-8 bytes: the shared key first, then
  each issued agent key — same accept/reject semantics, constant-time
  comparison so response timing does not reveal how much of a wrong
  key was correct (Peyton review item, 2026-12-07).
- Documented the revocation caveat: the shared key is always
  accepted, so revoking an agent key does not lock out a device that
  also holds the shared key — an agent that must be individually
  revocable is issued only a per-agent key, never the shared one.
  Recorded in the `ApiKeys` class Javadoc and the README contract
  summary; `HTTP-CONTRACT.md` says nothing about the revocation model,
  so it is untouched. The shared-key/per-agent-key model itself is
  unchanged (PRD 5.3: "per-agent key if possible so it can be revoked
  per device"); the interpretation is logged in PRD-update.md.
- Tests: `ApiKeysTest.rejectsKeysThatOnlyNearlyMatch` — prefixes,
  suffixes, and one-character variants of a valid shared or agent key
  are rejected, pinning whole-key comparison. Existing accept/
  revoke tests unchanged.
- `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn -q verify`: green —
  full suite passes (119 tests), checkstyle clean.
- Checked off the housekeeping TODO item; committing only this item's
  files (ApiKeys, ApiKeysTest, README, TODO.md, PRD-update.md,
  ACTIONS.md). No Swift changes, no new dependencies.

## Item 26 — Aggregator + bundle build (2026-12-09)

- Restructured into a Maven aggregator: root `pom.xml` is now
  `packaging=pom` (parent `org.dempsay.maven:dempsay-felix-parent:1.0.0`)
  with a single module `heed-app`; `src/` moved unchanged to
  `heed-app/src/` (main, test, and the `.junit` marker) via `git mv` —
  every file is a pure rename.
- `heed-app/pom.xml` carries the previous dependency set (exceptional,
  aether-api, aether-store-fs, aether-store-memory test, jackson-databind)
  plus `junit:junit:4.13.2` (test): the tests are JUnit 4, and the felix
  parent has no `junit-support` profile, so the dependency is declared
  explicitly. Bundle headers come from the parent's bnd-maven-plugin
  wiring; no module-level bnd config was needed (`felix.bundle.exportcontents`
  stays empty — the app bundle exports nothing).
- One formatting-only source change was unavoidable: `HeedConfig`'s compact
  constructor had `{` and its first statement on one line, which the new
  parent's checkstyle config (`dempsay-checkstyle-java21.xml`, with
  LeftCurly/SingleSpaceSeparator) rejects; the old `dempsay.org.xml` had no
  such rules. The line was split — no behavior change.
- `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn verify`: green —
  123 tests pass, checkstyle 0 violations.
- Bundle headers verified in `heed-app/target/heed-app-1.1.0-SNAPSHOT.jar`:
  `Bundle-SymbolicName: org.dempsay.heed.heed-app`, bnd-generated
  `Import-Package` (jackson, aether, exceptional, com.sun.net.httpserver),
  `Private-Package: org.dempsay.heed`.
- Items 27–29 not touched. Note: the Dockerfile still references the old
  root `target/` layout and will need the item 29 alignment.

## Item 28 — heed-store module + HeedStoreFactory (2026-12-09)

- Extracted the seven Aether store adapters (`AetherPresenceEventStore`,
  `AetherCheckInEntryStore`, `AetherMappingRecordStore`,
  `AetherPromptReplyStore`, `AetherDailySummaryStore`,
  `AetherStructuredRecordStore`, `AetherUnmatchedPostStore`) out of
  heed-app into a new `heed-store` module under package
  `org.dempsay.heed.store`. Moves are pure `git mv` renames plus the
  package-line rewrite; no adapter logic changed.
- New `HeedStoreFactory` (final, private constructor, static
  `create(boolean persistent, Path dataDir)`) returns a
  `HeedStoreGraph` record exposing the seven heed-core port interfaces.
  Persistent branch builds `FileSystemAetherResourceStore`s under
  `dataDir/<name>` with the same fixed directory names the launcher used
  (`presence-events`, `entries`, `mappings`, `replies`, `summaries`,
  `structured`, `unmatched-posts`) and creates `dataDir` itself;
  in-memory branch uses `InMemoryAetherResourceStore` and ignores
  `dataDir`.
- `HeedLauncher` now obtains stores from the factory; its inline adapter
  construction, `fs(...)` helper, and `Files.createDirectories` call were
  removed. The launcher's previously-dead `structured` variable was
  dropped (verified dead via `git show`); the factory still creates the
  `structured` directory, so the on-disk layout is unchanged.
- `HeedStoreTest` moved to heed-store tests (direct adapter
  construction, exact directory names preserved). The nine heed-app
  tests were rewritten to port-typed fields fed by
  `HeedStoreFactory.create(false, null)`; `DailySummarizerTest`'s
  fault-injection store stays a directly-constructed anonymous
  `AetherResourceStore` wrapper (aether-api kept test-scoped in
  heed-app for it).
- `heed-store/pom.xml`: parent `org.dempsay.heed:heed`, exports
  `org.dempsay.heed.store` via `felix.bundle.exportcontents` (same
  pattern as heed-api/heed-core); deps heed-api, heed-core, exceptional,
  aether-api, aether-store-fs, aether-store-memory (compile) + junit
  (test). heed-app pom: added heed-store, dropped aether-store-fs and
  aether-store-memory, aether-api narrowed to test scope.
- `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn clean verify`: green —
  heed-store 7/7, heed-app 116/116, zero failures. Manifests verified:
  heed-store exports `org.dempsay.heed.store` (version 1.1.0), heed-app
  imports it with `[1.1,2)`; no package split across bundles.
- Changes staged, not committed. TODO.md untouched (items 27/28 remain
  unticked by design).

## 2026-12-09 — TODO 29: Exec jar + Docker alignment

- `heed-app/pom.xml`: maven-shade-plugin 3.6.0 at the `package` phase
  attaches `heed-app-1.1.0-SNAPSHOT-exec.jar`
  (`shadedArtifactAttached=true`, `shadedClassifierName=exec`,
  `createDependencyReducedPom=false`) with `ManifestResourceTransformer`
  Main-Class `org.dempsay.heed.HeedLauncher` (the actual launcher
  package; the TODO 29 AC's `org.dempsay.heed.app.HeedLauncher` name
  predates the module extraction and was not applied) plus
  `ServicesResourceTransformer`, and signature/module-info filters. The
  main artifact stays the bnd bundle.
- Reversed the earlier decision to keep `aether-api` test-scoped in
  heed-app: a direct test-scope declaration overrides the transitive
  compile scope from heed-store, which kept Aether classes out of the
  shaded jar and broke the launcher's persistent-store path with
  `NoClassDefFoundError` on first smoke run. The declaration is removed
  (with a comment); tests still compile via the transitive compile
  scope, and the bundle is unaffected because no main source touches
  Aether.
- `HeedLauncher.main` gained a `--probe` delegation to `HealthProbe` so
  the single exec jar serves both service and health check; `HealthProbe`
  already honored `HEED_PORT` (read at line 13, default 18765).
- `.dockerignore` limits the Docker build context to the Dockerfile and the
  host-built executable jar. The documented `mvn clean install` prevents the
  Dockerfile wildcard from matching multiple stale executable jars.
- `Dockerfile` rewritten runtime-only: `eclipse-temurin:21-jre`, copies
  `heed-app/target/*-exec.jar` to `/app/heed.jar`, unprivileged `heed`
  user, `EXPOSE 18765`, `VOLUME /data`, `ENTRYPOINT ["java","-jar",
  "/app/heed.jar"]`, health check `java -jar /app/heed.jar --probe`.
  No Maven stage (sibling SNAPSHOT deps live only in host `~/.m2`).
- `compose.yaml` health check changed from
  `java -cp ... org.dempsay.heed.HealthProbe` to
  `["CMD","java","-jar","/app/heed.jar","--probe"]`.
- README Run section now uses
  `java -jar heed-app/target/heed-app-1.1.0-SNAPSHOT-exec.jar` and
  notes the runtime-only image; TODO.md item 29 ticked with a Done note.
- Verification, `JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn -q
  clean verify`: green. Surefire total 123 tests, 0 failures/errors/
  skipped. Manifests: exec jar has `Main-Class:
  org.dempsay.heed.HeedLauncher` and 43 `org/dempsay/aether/api`
  entries; main jar stays a pure bundle (`Bundle-SymbolicName:
  org.dempsay.heed.heed-app`, Import-Package `[1.1,2)`, no Main-Class).
- Functional smoke from the exec jar: `HEED_API_KEY_FILE` set,
  `HEED_PORT=18766` — `GET /health` returned 200,
  `java -jar ... --probe` exited 0 (and exited 1 against a dead port,
  proving HEED_PORT is honored), clean SIGTERM shutdown. `docker build
  -t heed:todo29-verify .` succeeded (image removed afterwards).
- Committed in `47bc17f`; TODO 25 remains untouched.

Follow-up TODOs added after review: keep the Docker context constrained, document
one canonical clean-build command, guard the executable-jar wildcard assumption,
cover the `--probe` branch, and remove stale history wording.
