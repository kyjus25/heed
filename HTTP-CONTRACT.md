# Heed HTTP Contract (first release)

**Status:** Draft for review  
**Audience:** Java Studio service and Swift macOS agent  
**Base URL:** `http://10.6.66.221:18765`

This is a single-user LAN contract. The Java service is authoritative for persisted presence, entries, policy, and backend configuration. Swift remains locally state-aware so it can continue operating while the service is unavailable.

## Transport and common behavior

- Plain HTTP on the trusted LAN; no host discovery in the first release.
- Every data request requires `X-Heed-Api-Key` (only `GET /health` and the static `GET /timeline` shell are unauthenticated).
- Swift reads the key from the first source that supplies one: the `HEED_API_KEY` environment variable, then `~/.config/heed/api-key` (used only when owned by the current user with mode `0600`), then the macOS Keychain (generic password, service `org.dempsay.heed.agent`, account `api-key`) last. If no source has a key, Swift queues locally and warns.

- All JSON requests and JSON responses use `Content-Type: application/json`.
- Timestamps are ISO-8601 strings representing UTC instants, normally ending in `Z`.
- `zone` is the IANA zone associated with the client timestamp. Swift uses the Mac's current system zone for display and sends that zone separately.
- Successful POSTs return `200`. `/events` returns a JSON result describing accepted, duplicate, and rejected items; `/entries` and `/replies` return an empty body.
- Client-generated UUIDs are required for events, entries, and replies. Swift retains them across retries; the service deduplicates by ID. Deduplication records are retained for at least `offlineQueueRetentionSeconds + maxClockSkewSeconds` after receipt (and may be retained longer), so retries of queued items cannot create duplicates.
- `400` means malformed/invalid payload or a timestamp too far in the future; do not retry automatically. Future timestamps are rejected only when they are later than receipt time plus the configured clock-skew limit. Older timestamps are valid when they remain within the offline-queue retention window.
- `401` means missing/invalid API key; stop synchronization and warn.
- `404` means unknown path and has an empty body.
- `405` means wrong method, has an empty body, and includes an `Allow` header.
- `500` or a network/timeout failure is transient; retain queued data and retry later.

## `GET /state`

Returns the current prompt policy, optional prompt text, optional away window, optional open Jira sub-tasks, and the current configuration version. `configVersion` is a stable hash of the canonical effective configuration (including defaults), not a startup-generated value; the same effective configuration produces the same version across service restarts. This is a synchronization/reconciliation call, not a required polling loop.

Swift calls it on startup, reconnect, after flushing offline data, and after posting an event, entry, or reply when it needs refreshed state.

Request headers:

```text
X-Heed-Api-Key: <key>
X-Heed-Config-Version: <last-known-config-version>   # optional
```

Response example when configuration changed:

```json
{
  "policy":"ask",
  "prompt":"What are you working on?",
  "configVersion":"sha256:example-canonical-config-hash",
  "config": {
    "promptCadenceSeconds":2700,
    "idleThresholdSeconds":900,
    "awayThresholdSeconds":1800,
    "inputLullSeconds":5,
    "offlineQueueRetentionSeconds":1209600,
    "maxClockSkewSeconds":300,
    "workingHours":[
      {"days":["MONDAY","TUESDAY","WEDNESDAY","THURSDAY","FRIDAY"],"start":"08:00","end":"17:00"}
    ],
    "timeZone":"America/Chicago"
  },
  "awayWindow":{"start":"2026-12-08T14:00:00Z","end":"2026-12-08T14:35:00Z"},
  "subTasks":[
    {"id":"SP-12","title":"Lab 1 migration"}
  ]
}
```

When `X-Heed-Config-Version` matches the current version, `config` is omitted. `configVersion` is returned every time. `awayWindow`, `prompt`, `subTasks`, `nextPromptAt`, and `suppressedUntil` are omitted when not applicable/unavailable. `nextPromptAt` is the next time a prompt may become due under the current policy. `suppressedUntil` is the end of a user-requested prompt suppression, such as `in-a-meeting`; it does not represent a presence state. Policy values are exactly `quiet`, `ask`, and `away-recovery`; `prompt` is present only for `ask` or `away-recovery`. Swift treats unknown policy values as `quiet`.

Backend configuration is authoritative. Swift caches the last successfully applied version and configuration at `~/Library/Application Support/Heed/config-cache.json` and uses it offline. If no cache exists, built-in defaults apply:

- prompt cadence: 2700 seconds
- idle threshold: 900 seconds
- away threshold: 1800 seconds
- input lull: 5 seconds
- queue retention: 1209600 seconds
- max clock skew: 300 seconds
- working hours: Monday-Friday, 08:00-17:00
- working-hours zone: backend-configured; default `America/Chicago`

## `POST /events`

Reports one or more presence transitions. Swift sends events immediately while online and queues them while offline. Presence is recorded all day; working hours gate scheduled prompts, not event capture.

Request body is a JSON array:

```json
[
  {"id":"event-uuid","type":"active","timestamp":"2026-12-08T15:30:00Z","zone":"America/Chicago"}
]
```

`type` is one of `active`, `idle`, `locked`, or `woke`. Valid items are accepted in original order. A repeated ID is a silent no-op. Validation is per item: one malformed item does not reject valid items in the same batch. The response is `200` with a JSON result describing each rejected item; rejected items include their array index, ID when available, and reason. Swift drops rejected items that are permanent payload errors and retains/retries only items affected by a transient failure.

Example response for a partially accepted batch:

```json
{
  "accepted": ["event-uuid-1"],
  "duplicates": ["event-uuid-2"],
  "rejected": [
    {"index":2,"id":"event-uuid-3","reason":"timestamp is too far in the future"}
  ]
}
```

## `GET /events?day=`

Read-only, authenticated endpoint returning presence transitions for a single day in the service's configured display zone, ordered chronologically ascending.

- `day` is required and accepts `today` or an ISO-8601 date (`yyyy-MM-dd`), both interpreted as calendar days in the service's configured display zone (`HEED_TIME_ZONE`, default `America/Chicago`).
- `GET /events` without a `day` parameter returns `405` with `Allow: POST`.
- Malformed `day` values return `400`.

Response (`200`, `Content-Type: application/json`):

```json
[
  {
    "id": "event-uuid",
    "type": "active",
    "timestamp": "2026-12-08T15:30:00Z",
    "zone": "America/Chicago"
  }
]
```

`type` is one of `active`, `idle`, `locked`, or `woke`. `timestamp` is an ISO-8601 UTC instant string and `zone` is the IANA zone string.

## `POST /entries`

Stores a check-in. Swift sends the raw user response in `notes`; `activity` is optional. The backend/Ollama may derive or normalize an activity when it is absent. Raw notes are always preserved, including when Ollama is unavailable.

```json
{
  "id":"entry-uuid",
  "timestamp":"2026-12-08T15:30:00Z",
  "zone":"America/Chicago",
  "activity":"Lab 4 infrastructure migration",
  "notes":"Updated HAProxy configuration",
  "windowStart":"2026-12-08T14:45:00Z",
  "windowEnd":"2026-12-08T15:30:00Z",
  "presenceEventIds":["event-uuid-1","event-uuid-2"],
  "splits":[
    {"activity":"Lab 4 infrastructure migration","minutes":35},
    {"activity":"Metabase investigation","minutes":10}
  ],
  "subTaskId":"SP-12",
  "correctsId":null
}
```

`notes`, `activity`, `windowStart`, `windowEnd`, `presenceEventIds`, `splits`, `subTaskId`, and `correctsId` are optional. Missing notes are treated as an empty string. Swift includes `subTaskId` only when the user explicitly selects a Jira suggestion from `/state`; otherwise matching is backend-owned. Splits normally contain activity names and minutes; Jira matching remains backend-owned.

Window rules:

- Swift includes window bounds when available, especially for offline entries.
- `presenceEventIds` explicitly relates the entry to the events covering it when known.
- The backend derives the authoritative window from stored events, even when client bounds are supplied.
- If referenced events have not arrived or cannot reconstruct a window, the backend accepts the entry and uses the submitted bounds as fallback.
- If referenced events arrive later and produce a different window, the original entry and client bounds remain unchanged; an internal reconciliation record preserves the later event-derived result.

## `GET /entries?day=`

Read-only, authenticated endpoint returning persisted check-in entries for a single day in the service's configured display zone, ordered newest first.

- `day` is required and accepts `today` or an ISO-8601 date (`yyyy-MM-dd`), both interpreted as calendar days in the service's configured display zone (`HEED_TIME_ZONE`, default `America/Chicago`).
- `GET /entries` without a `day` parameter returns `405` with `Allow: POST`.
- Malformed `day` values return `400`.

Response (`200`, `Content-Type: application/json`):

```json
[
  {
    "id": "entry-uuid",
    "timestamp": "2026-12-08T15:30:00Z",
    "notes": "Updated HAProxy configuration",
    "windowStart": "2026-12-08T14:45:00Z",
    "windowEnd": "2026-12-08T15:30:00Z",
    "zone": "America/Chicago",
    "splits": [
      {"subTaskId": "SP-12", "minutes": 45}
    ],
    "correctsId": "prior-entry-uuid",
    "parsed": true
  }
]
```

`timestamp`, `windowStart`, and `windowEnd` are ISO-8601 UTC strings; `zone` is the IANA zone string; `splits` is an array of `{subTaskId, minutes}` (empty array when unsplit, numeric minutes); `correctsId` is omitted when null; `parsed` is a boolean indicating whether Ollama structured the entry's notes.

## `POST /replies`

Queues a response to a due prompt. Swift presents the user with a duration when `in-a-meeting` is selected: 15-minute increments from 15 through 120 minutes.

```json
{
  "id":"reply-uuid",
  "kind":"in-a-meeting",
  "durationMinutes":45,
  "timestamp":"2026-12-08T15:30:00Z",
  "zone":"America/Chicago"
}
```

`kind` is `snooze-15` or `in-a-meeting`. `durationMinutes` is required for `in-a-meeting` and must be one of `15`, `30`, `45`, `60`, `75`, `90`, `105`, or `120`; it is omitted for `snooze-15`. Meeting suppression starts at the reply's `timestamp` and ends at `timestamp + durationMinutes`, exposed by `/state` as `suppressedUntil`. If an offline meeting reply has already expired when received, it is accepted idempotently as a no-op and does not extend suppression. Replies are idempotent by ID.

## `GET /week`

Returns the **current week's** rollup JSON (Monday through Sunday in the service's configured working-hours zone). The endpoint is read-only, authenticated, and covers the current week only (there is no week query parameter). Swift may display it but does not depend on it for prompting.

Response (`200`, `Content-Type: application/json`):

```json
{
  "weekStart": "2026-12-07",
  "weekEnd": "2026-12-13",
  "subTasks": [
    {"subTaskId": "SP-12", "subTaskTitle": "Lab 1 migration", "recordedMinutes": 60}
  ],
  "unplannedMinutes": 15,
  "displayZone": "America/Chicago"
}
```

`displayZone` is the service's configured display zone (`HEED_TIME_ZONE`, default `America/Chicago`, with `"Z"` normalized to `"UTC"`), the same zone used by `GET /entries?day=`, `GET /events?day=`, and the `GET /timeline` shell. The native Swift timeline window resolves its zone from `GET /week` before issuing any day query and performs all calendar math and rendering in that zone.

## `GET /timeline`

Unauthenticated, read-only endpoint serving the self-contained day/week timeline web page shell (`Content-Type: text/html; charset=utf-8`, `Cache-Control: no-store`). Non-`GET` methods return `405` with `Allow: GET`.

- The served HTML shell carries no user data.
- The served shell injects the service's configured display zone (`HEED_TIME_ZONE`, default `America/Chicago` — the same zone used by `GET /entries?day=`, `GET /events?day=`, and `GET /week`) into page metadata (`<meta name="heed-display-zone" content="...">`).
- All timeline calendar semantics — "today", week boundaries (Monday–Sunday), URL `?date=yyyy-MM-dd` parameters, `?day=` query parameters sent to `/entries` and `/events`, presence day-track boundaries (including DST transitions), and rendered timestamps — operate in the service's configured display zone rather than the browser's local timezone.
- The browser prompts for the API key once, keeps it in `sessionStorage` only (never in URLs), and sends it via the `X-Heed-Api-Key` header on all fetches to `/entries?day=`, `/events?day=`, and `/week`.

## Offline behavior

Swift stores queued events, entries, and replies at `~/Library/Application Support/Heed/offline-queue.json` with user-only permissions. It retains items for the backend-configured retention period (default 14 days), discards expired items, and shows a persistent menu-bar warning while synchronization is not succeeding.

On reconnect, Swift flushes in this order while preserving original order within each type:

1. presence events;
2. entries;
3. replies.

Swift then calls `/state` to reconcile policy and configuration. Offline prompting uses cached backend configuration, or built-in defaults if no cache exists. The offline canned prompt is `What are you working on?`; away recovery has a separate built-in recovery prompt. One-tap replies remain available offline and are queued.
