# Heed Product Requirements Document

**Status:** Draft
**Version:** 0.2
**Owner:** Shawn Dempsay
**Name:** Heed (final; working name was "Pulse Check")
**Target runtime:** Java 21 (Studio service), macOS 14+ (agent)
**Primary persistence:** Aether filesystem store (JSON files) on the Mac Studio

## 1. Product summary

Heed is a personal, idle-aware time-tracking system. A thin
native macOS agent senses presence (active, idle, locked, away) and
prompts Shawn for check-ins only when he is actually at the machine.
A brain service running on the Mac Studio next to Ollama owns the
schedule, decides what to ask, parses free-text replies into structured
records, and stores them.

The first release provides:

- Idle/lock/wake sensing on the Mac with presence intervals
- Prompt policy: ask only when active; away-recovery questions on return
- Ollama-assisted prompt phrasing and reply parsing (fail-soft to canned prompts)
- Aether-persisted entry and event stores with presence-anchored time windows
- Working-hours concept: prompts and cadence only inside configured hours
- HTTP/JSON API between agent and service
- Weekly rollup: planned (SP sub-tasks) vs actual

The first release does **not**:

- Write to Jira automatically (worklog sync is a later release)
- Track applications, windows, or keystroke content
- Support multiple users or devices
- Provide a UI beyond the read-only backend timeline view (issue #23) and the read-only Swift menu-bar timeline window (issue #24) (rollup is CLI/agent-readable first)

## 2. Problem

Shawn keeps a weekly plan (SP Jira: Initiative + weekly Task + focus
Sub-tasks) but is bad at time tracking. Existing check-in habits fail
because:

- Pings arrive when he is away from the machine, so answers are guesses
- Wall-clock estimates ignore idle time, inflating or deflating totals
- There is no record of what changed between plans and reality

The result: the weekly plan exists but actuals do not, so the pitch to
the team (and to himself) has no evidence.

## 3. Goals

1. Capture "what am I doing now" and "what did I do since last check-in"
   with minimal typing effort.
2. Anchor every estimate to observed presence, not wall clock.
3. Never prompt while Shawn is away; use away time as estimation signal.
4. Keep the store append-only and persisted through Aether (filesystem store), human-inspectable.
5. Keep the brain (LLM) optional: the system must record entries even if
   Ollama is down.
6. Produce a weekly planned-vs-actual rollup suitable for pitching.

## 4. Non-goals for the first release

- Jira worklog writes (read-only mapping to sub-tasks is allowed)
- Automatic activity detection beyond presence (no window/app tracking)
- Multi-user, multi-device, or cloud sync
- Native AI on the Mac (all LLM work happens on the Studio)
- GUI for the Studio service (HTTP API + CLI only)

Decision (Shawn, 2026-12-08): the SP sub-task source is a read-only
Jira client. It is hidden behind a `SubTaskCatalog` port with a fake
for tests, so the daily job and `/state` never depend on Jira being
reachable. Credentials come from config or environment variables and
are never committed. No writes to Jira, ever. Any new dependency the
client brings is flagged in the review request.

## 5. Architecture

Two components, one contract:

### 5.1 Mac agent (Swift, menu-bar app)

- Presence sensing: `CGEventSource` idle time (single source; combined
  session state), NSWorkspace notifications for screen lock/sleep/wake.
  No Accessibility permission required.
- Emits presence events to the service; batches and retries offline.
- Surfaces prompts as native notifications with a quick-reply field.
- Fallback UI: menu-bar badge and popover that holds the pending prompt
  until answered (Focus modes can silently suppress notifications).
- Polls the service for prompt policy; only prompts when policy says
  ask **and** the machine is active.
- Offline mode: when the Studio is unreachable, the agent keeps
  prompting on its own local 45-minute active timer with canned prompts.
  Check-in answers and presence events are saved to a local queue with
  unique ids and UTC timestamps, then flushed in order when the Studio is
  reachable again. The service drops any id it has already seen, so
  retries never double-count.
- Offline queue retention: cap at 14 days; show a menu-bar warning if the
  queue cannot sync, so a long stretch away from home cannot grow it
  without limit or quietly lose entries.

### 5.2 Studio service (Java 21)

- HTTP server: JDK `com.sun.net.httpserver.HttpServer` with a thin
  adapter (mirrors the agent-hub `HttpAdapter` pattern; no framework).
- Scheduler: decides cadence inside configured working hours only; skips
  weekends. Cadence counts 45 minutes of *active presence* since the last
  check-in, not 45 wall-clock minutes.
- Prompt policy + reply parsing via Ollama (`http://10.6.66.221:11434`);
  canned fallback prompts when Ollama is unreachable. Short timeout on
  prompt phrasing so a slow model never delays a prompt.
- Store: Aether filesystem store (`aether-store-fs`) for entries and
  presence events; append-only semantics enforced at the service layer.
- Mapping records: written as separate append-only records referencing
  entry ids, never as edits. Snapshot sub-task title and id at mapping
  time so history does not drift when SP plans change mid-week.
- Re-parse sweep: once Ollama is back, re-parse entries with
  `parsed: false` so offline answers end up structured like the rest.
- Rollup: reads the store, maps entries to SP sub-tasks, emits weekly
  planned-vs-actual. Review/redact step before any rollup leaves the
  machine (notes can contain anything).

### 5.3 HTTP contract (first release)

- `GET /state` — agent asks whether a prompt is due; returns policy
  (ask / quiet / away-recovery) plus open SP sub-tasks for context.
  Defined poll interval and backoff when the service is down.
- `POST /events` — agent reports presence transitions
  (active/idle/locked/woke), batched. Each event carries an
  agent-generated id; the service deduplicates on it.
- `POST /entries` — a check-in record: timestamp, task, sub-task,
  elapsed estimate, notes, presence window. Elapsed is derived from the
  presence window, not estimated by Shawn. One entry may carry multiple
  sub-tasks with a split.
- `GET /week` — weekly rollup JSON.

Auth: shared API key header (single user, LAN only). Key read from the
first source that supplies one: `HEED_API_KEY` env var, then
`~/.config/heed/api-key` (only when owned by the current user with mode
`0600`), then Keychain on the Mac last. Studio listener binds
to the LAN interface, not 0.0.0.0. Per-agent key if possible so it can be
revoked per device.

Clock: store UTC instants plus the zone; the service owns working-hours
math. Guard against agent/Studio clock skew when deriving presence
windows.

Decision (Shawn, 2026-12-08): the check-in window is derived from
stored presence events, not from agent-reported bounds. The clock-skew
guard remains as a sanity check on incoming timestamps (reject entries
whose windowEnd/timestamp is later than now + maxClockSkew), but the
window itself is computed from the event stream the service has stored.

## 6. Functional requirements

- FR-1: The agent must not prompt when the machine has been idle beyond
  the configured threshold (default 15 minutes).
- FR-2: On return from away (> 30 minutes), the service asks a
  recovery question covering the away window instead of a normal
  check-in. Hold a due prompt until there is a short input lull (a few
  seconds without typing) so it does not land mid-sentence. Provide
  one-tap "snooze 15" and "in a meeting" replies.
- FR-3: Every entry records the presence window it covers, derived from
  observed events, not wall clock. Elapsed time is derived from the
  presence window; Shawn corrects rather than estimates.
- FR-4: Replies are parsed by Ollama into structured records; parse
  failures fall back to storing the raw text with a `parsed: false`
  flag, never dropping the entry. A re-parse sweep runs once Ollama is
  back to structure previously unparsed entries.
- FR-5: The service must accept entries while Ollama is down.
- FR-6: The store is append-only; corrections append a new entry
  referencing the original id. Mapping results are separate append-only
  records referencing entry ids, never edits.
- FR-7: The weekly rollup lists planned sub-tasks vs recorded time and
  unplanned time. Mapping records snapshot sub-task title and id at
  mapping time so history does not drift.
- FR-8: Working hours are configurable (default: Mon–Fri, 08:00–17:00
  America/Chicago) and gate *prompting*; no prompts or cadence decisions
  outside them.
- FR-9: Presence tracking is not bounded by working hours: the agent
  records events all day, so early departures (e.g. 16:00) and late
  work (e.g. 19:00–20:00) are captured as actuals. Outside working
  hours the service may prompt only on an active machine, never on a
  schedule.
- FR-10: Entries and events persist through Aether store ports; the
  service must be unit-testable with `aether-store-memory`.
- FR-11: Check-in entries are stored without requiring a sub-task
  mapping. A daily summarization job (first active event of the day,
  plus catch-up for any missed days) maps the previous day's hits to SP
  sub-tasks; unmatched work is batched into one no-carrier post per day
  (not one per entry) to add new sub-tasks.
- FR-12: Offline mode: when the Studio is unreachable, the agent keeps
  prompting on its own local 45-minute active timer with canned prompts.
  Answers and presence events are queued locally with unique ids and UTC
  timestamps, then flushed in order when the Studio is reachable. The
  service deduplicates on id so retries never double-count.
- FR-13: Offline queue retention: cap at 14 days; menu-bar warning if
  the queue cannot sync.
- FR-14: One entry may carry multiple sub-tasks with a split, so a
  45-minute window spanning two tasks is not misattributed.
- FR-15: Retention / archiving for raw presence events once they are
  rolled into entries (append-only fs store grows fast).

## 7. Open questions

- Prompt cadence: 45 minutes of *active presence* since the last
  check-in during working hours (Shawn, 2026-12-07; refined by Peyton
  2026-12-07). Event-driven detection (task switch) is a future
  experiment, not release 1.
- Working-hours default: Mon–Fri 08:00–17:00 CT — confirmed by Shawn;
  tracking extends beyond hours (early leaves ~16:00, late work to
  19:00–20:00 are captured).
- SP sub-task mapping: entries are stored first, mapped later. A daily
  summarization (first active event of the day, plus catch-up for missed
  days) ties hits to existing SP sub-tasks (or flags unmatched work);
  unmatched items are batched into one no-carrier post per day. Mapping
  records snapshot sub-task title and id at mapping time. Mapping is
  never a prompt-time requirement.
- Swift agent repo location: resolved — the agent lives in this
  repository under `agent/` (Shawn, 2026-12-07).
- Rollup output format: Markdown report (Shawn, 2026-12-07). JSON may
  remain as the API representation; the pitch artifact is Markdown.
  Review/redact step before any rollup leaves the machine.
- Work Mac security policy: approved (Shawn, 2026-12-07) — a
  self-built macOS menu-bar app calling the Studio over the LAN is OK
  under Shawn's work security policy.

## 7a. Build & review workflow (Shawn, 2026-12-07)

- Round 1: nanobot scaffolds and builds the Java backend in this repo.
- At each checkpoint: run the local code-review tool
  (`~/tools/code-review/code-review repo --config
  ~/tools/code-review/config.json`, Ollama qwen4) and fix findings.
- Then ask Peyton (Agent Hub `heed`) to review: full review written to
  disk in this repo, summary posted back in `heed`.
- Presence design inputs from Peyton (engineering, 2026-12-07):
  CGEventSource + NSWorkspace (no Accessibility permission),
  return-from-away prompt is highest value, append-only event log
  (UTC storage, CT display), LLM proposes / Shawn confirms before any
  Jira write, service localhost/tailnet-only, Jira adapter coordinated
  with Foreman.
- Full review feedback folded in from Dexter (ba8c9fae) and Peyton
  (29726270, e83285aa) on the `heed` channel, 2026-12-07: derived
  elapsed, split entries, mapping snapshots, offline agent with local
  timer + canned prompts, poll interval/backoff, clock skew guard,
  Keychain auth, LAN-only bind, retention for raw presence events,
  offline queue cap + warning, re-parse sweep, rollup redact step,
  input-lull hold, snooze/meeting quick replies.

## 8. Pitch outline (for Agent Hub `engineering`)

1. Problem: weekly plan without actuals; check-in tools ping the absent.
2. Insight: presence-aware prompting turns estimates into observations.
3. Demo: one day of entries + weekly rollup.
4. Ask: adopt the check-in loop alongside the SP weekly plan.

## 9. README voice

The README must carry the same fun prose as the `exceptional` and
`no-carrier` READMEs: a hook, a vibe section, self-aware humor about
the problem (time tracking that pings you when you're gone), and a
light technical voice. Not corporate, not dry. Draft it when the
service skeleton exists so the jokes can reference real behavior.
