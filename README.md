# heed

*Or: The Time Tracker That Knows You Were Just in the Shower*

Every time-tracking tool ever built has the same fatal flaw: it asks
"what were you working on?" at the exact moment you were making
sandwiches. You were not working on anything. You were a person. The
tracker calls this "unplanned time" and files it under guilt.

Heed exists because I got tired of logging back into a time tracker
after an hour away from my desk and being asked, with a straight
face, what I had been doing for the last forty-five minutes.

So heed watches the machine first. When you are away — lid closed,
meeting, sandwiches — it stays quiet. When the machine comes back,
it asks the question that actually matters: *what happened while you
were gone?* One tap answers it. That is the whole pitch.

## The Vibe

A single-user LAN service and a menu-bar agent that between them
pry a real picture of where the day went out of presence events,
check-ins, and one-tap replies — then roll it up weekly. It runs on
the JDK's `com.sun.net.httpserver`, stores everything append-only in
Aether, and optionally asks Ollama to phrase the prompts and parse
the answers. When Ollama is down, nothing is dropped: raw text is
kept, flagged `parsed: false`, and re-parsed on a sweep once Ollama
returns. The system would rather keep your messy truth than lose it
to an unavailable language model.

It is deliberately not a product. No accounts, no sync, no telemetry,
no onboarding flow that ends in a demo video. It binds one LAN
interface (never `0.0.0.0`), every request carries an API key, and
the agent queues everything offline for up to two weeks and flushes
it in order when the service comes back. The jokes are self-aware;
the clock-skew handling is not.

## Pieces

| Piece | What it is | Where |
|---|---|---|
| **Studio service** | Java 21, Maven, no framework. Endpoints, scheduler, stores, Ollama client, weekly rollup. | this repo, `src/main/java/org/dempsay/heed` |
| **Mac agent** | Swift 6 / SwiftPM, macOS 14+ menu-bar app. Presence sensing, event emission, offline queue. | this repo, `agent/` |
| **The contract** | The single source of truth for the wire between them. | [`HTTP-CONTRACT.md`](HTTP-CONTRACT.md) |
| **The design** | Requirements, decisions, and the voice mandate. | [`PRD.md`](PRD.md) |

Note on names: the Maven coordinates and Java package used to say
`pulse-check` / `org.dempsay.pulse` — the working name. They are now
`org.dempsay.heed:heed` in package `org.dempsay.heed`, and the jar is
`heed-1.1.0-SNAPSHOT.jar`.

## Build

Java 21, Maven, and the `dempsay` parent plus `exceptional` /
`aether` snapshots in your local repository (as in the rest of the
`dempsay.org` ecosystem):

```bash
JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn clean install
```

The `JAVA_HOME` prefix is macOS-specific: `/usr/libexec/java_home` is a macOS
helper that selects the JDK 21 installation. On Linux, set `JAVA_HOME` to your
JDK 21 path instead (e.g. `export JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64`)
or run `mvn` directly if the default JDK is already 21. Heed builds are
Studio-only (macOS) in practice, so the macOS form is the canonical one here.

That runs the test suite — endpoint tests stand up a real
`HttpServer` on loopback and hit it with a real `HttpClient`, because
a stub that agrees with your assumptions is not a test.

The agent builds with SwiftPM (macOS 14+):

```bash
cd agent
swift build
swift test
```

## Run

For a local foreground run, provide an API-key file and launch the production
entry point. Defaults are `HEED_BIND_ADDRESS=127.0.0.1`, `HEED_PORT=18765`,
`HEED_DATA_DIR=/data`, `/run/secrets/heed_api_key`,
`http://host.docker.internal:11434`, model `qwen4`, and
`America/Chicago`:

```bash
HEED_API_KEY_FILE=/path/to/heed_api_key \
  java -jar heed-app/target/heed-app-1.1.0-SNAPSHOT-exec.jar
```

Docker Compose uses `compose.yaml`, persists `/data`, and reads the key from
`secrets/heed_api_key` (create that file with mode 0600). The image is
runtime-only — there is no Maven stage in the Dockerfile — so build the
`-exec` jar on the host first (`JAVA_HOME="$(/usr/libexec/java_home -v 21)" mvn clean install`), then `docker compose up`.
The clean build is intentional: the Dockerfile wildcard expects one executable
jar in `heed-app/target`. The
Java service is containerized; the native Swift agent remains outside Docker on
macOS.

The service can also be assembled directly through `HttpAdapter`:

```java
final HeedConfig config = new HeedConfig(
        InetAddress.getByName("10.6.66.221"),
        18765,
        WorkingHours.defaults(), // Mon-Fri 08:00-17:00 America/Chicago
        HeedConfig.DEFAULT_OLLAMA_URL,
        apiKey,
        HeedConfig.DEFAULT_IDLE_THRESHOLD,
        HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
        HeedConfig.DEFAULT_INPUT_LULL);

final ExceptionalResponse<HttpAdapter> response = HttpAdapter.start(config);
final HttpAdapter adapter = response.response();
adapter.createContext("/state", stateEndpoint);
adapter.createContext("/events", eventsEndpoint);
adapter.createContext("/entries", entriesEndpoint);
adapter.createContext("/replies", repliesEndpoint);
adapter.createContext("/week", weekEndpoint);
// ... adapter.close() when shutting down
```

The bind address must name a specific interface in the Java service;
wildcard addresses are rejected at construction time. Docker supplies its
container interface explicitly because the published port is the deployment
boundary. Missing or blank API-key files fail startup closed.

time, so a typo cannot expose the service on every network the Studio
happens to be plugged into.

The agent runs as a foreground executable while it is being developed:

```bash
cd agent
swift run heed-agent
```

It reads the API key from the first source that supplies one: the
`HEED_API_KEY` environment variable, then `~/.config/heed/api-key`
(used only when owned by the current user with mode `0600`), then the
macOS Keychain last (reading or changing it can trip endpoint-security
tooling on managed machines; add it with `security add-generic-password
-s org.dempsay.heed.agent -a api-key -w`). The service base URL is
resolved the same way — `HEED_SERVICE_URL` environment variable, then
`~/.config/heed/service-url`, then the built-in default
`http://10.6.66.221:18765` — so a binary copied to another machine can
point at a different Studio without a rebuild; an explicitly configured
but invalid URL fails startup closed. If the key is
missing or rejected, the menu bar shows a warning and everything you
answer queues locally (14 days, `~/Library/Application Support/Heed/
offline-queue.json`) until it can sync, rather than syncing with a
guessed identity.

## The Contract, Briefly

Full detail lives in [`HTTP-CONTRACT.md`](HTTP-CONTRACT.md). The
shape:

- `GET /state` — the prompt policy (`ask`, `quiet`, or
  `away-recovery`) plus config, open Jira sub-tasks, and the current
  away window. The agent prompts only when the policy says `ask`
  *and* the machine is active.
- `POST /events` — batched presence transitions (`active`, `idle`,
  `locked`, `woke`). Every event has a client-generated UUID; a
  repeated id is a silent no-op, so offline retries never
  double-count your shower as a work session.
- `POST /entries` — a check-in. The presence window is never taken
  from the wire; the service derives it from the presence events it
  has stored, so the agent cannot talk the tracker into believing a
  sandwich was a standup.
- `POST /replies` — one-tap answers: `snooze-15` and `in-a-meeting`
  (15–120 minutes in 15-minute steps), both idempotent by id.
- `GET /week` — the weekly rollup: planned sub-tasks with recorded
  time against each, plus the unplanned time, which is the honest
  part.

Every request needs `X-Heed-Api-Key`. Per-agent keys exist so one
device can be revoked without disturbing the others — but the shared
key is always accepted, so an agent that must be revocable gets only
a per-agent key, never the shared one. Successful POSTs return 200;
`400` means do not retry, `500` or a timeout means retry later, and
`401` means stop and warn.

## Status

Backend items 2–13, 18, and 19 are done and test-covered. The Swift
agent's presence sensing, prompt UI, policy polling, offline queue, and
Keychain authentication (items 14–16) are done and test-covered. The task
list is [GitHub Issues](https://github.com/sdempsay/heed/issues) and work
logs live in issue comments; [`ACTIONS.md`](ACTIONS.md) and
[`TODO.md`](TODO.md) are kept as frozen history.
