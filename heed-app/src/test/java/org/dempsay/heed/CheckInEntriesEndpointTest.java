package org.dempsay.heed;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import java.net.InetAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

import org.dempsay.heed.api.CheckInEntry;
import org.dempsay.heed.api.PresenceEvent;
import org.dempsay.heed.api.PresenceEventType;
import org.dempsay.heed.api.SubTaskSplit;
import org.dempsay.heed.api.WorkingHours;
import org.dempsay.heed.core.config.HeedConfig;
import org.dempsay.heed.core.port.CheckInEntryStore;
import org.dempsay.heed.core.port.PresenceEventStore;
import org.dempsay.heed.store.HeedStoreFactory;
import org.dempsay.heed.store.HeedStoreGraph;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;

/**
 * Tests for {@link CheckInEntriesEndpoint}: the check-in window derived
 * from stored presence events (TODO item 18, FR-3, PRD 5.3), split
 * entries, entries without a sub-task mapping, entries without notes,
 * correction append, id dedup, the derived-elapsed contract (TODO
 * item 6, FR-3, FR-6, FR-11, FR-12, FR-14), the Ollama parse flag
 * (TODO item 9, FR-4, FR-5), and the non-POST 405 guard.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public class CheckInEntriesEndpointTest {

    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final ZoneId ZONE = ZoneId.of("America/Chicago");

    /** Timeout keeping the stubbed Ollama calls from ever stalling a test. */
    private static final Duration OLLAMA_TIMEOUT = Duration.ofSeconds(3);

    private CheckInEntryStore store;
    private PresenceEventStore eventStore;
    private HttpAdapter adapter;
    private StubOllama ollama;

    /** Adapters and stubs a test created beyond the shared ones. */
    private final List<AutoCloseable> extras = new ArrayList<>();

    /**
     * Starts the adapter over a fresh in-memory entry and event store
     * with a healthy stubbed Ollama.
     *
     * @since 1.0.0
     */
    @Before
    public void setUp() throws Exception {
        ollama = StubOllama.start(StubOllama.Mode.HEALTHY);
        final HeedStoreGraph stores = HeedStoreFactory.create(false, null);
        store = stores.entries();
        eventStore = stores.presenceEvents();
        final ExceptionalResponse<HttpAdapter> started = HttpAdapter.start(new HeedConfig(
                InetAddress.getLoopbackAddress(),
                0,
                WorkingHours.defaults(),
                HeedConfig.DEFAULT_OLLAMA_URL,
                "test-api-key",
                HeedConfig.DEFAULT_IDLE_THRESHOLD,
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                HeedConfig.DEFAULT_INPUT_LULL));
        assertTrue(started.wasNoError());
        adapter = started.response();
        adapter.createContext("/entries", new CheckInEntriesEndpoint(store, eventStore,
                Clock.fixed(Instant.parse("2027-01-01T00:00:00Z"), ZoneOffset.UTC),
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                new OllamaClient(ollama.url(), "test-model", OLLAMA_TIMEOUT)));
    }

    /**
     * Stops the adapter and every stub after each test.
     *
     * @since 1.0.0
     */
    @After
    public void tearDown() throws Exception {
        adapter.close();
        ollama.close();
        for (final AutoCloseable extra : extras) {
            extra.close();
        }
    }

    /**
     * Accepts an entry carrying multiple sub-task splits; the stored
     * entry round-trips through the port and its window derives from the
     * stored presence events (FR-3, FR-14).
     *
     * @since 1.0.0
     */
    @Test
    public void acceptsEntryWithSplits() throws Exception {
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")));
        final String entry = """
                {
                  "id": "entry-1",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "split across focus and reviews",
                  "splits": [
                    {"subTaskId": "st-1", "minutes": 30},
                    {"subTaskId": "st-2", "minutes": 15}
                  ]
                }
                """;

        assertEquals(200, post(entry, "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
        final CheckInEntry stored = all.response().get(0);
        assertEquals("entry-1", stored.id());
        assertEquals(Instant.parse("2026-12-07T14:45:00Z"), stored.timestamp());
        assertEquals(ZONE, stored.zone());
        assertEquals("split across focus and reviews", stored.notes());
        assertEquals(Instant.parse("2026-12-07T14:00:00Z"), stored.windowStart());
        assertEquals(Instant.parse("2026-12-07T14:45:00Z"), stored.windowEnd());
        assertEquals(List.of(
                new SubTaskSplit("st-1", Duration.ofMinutes(30)),
                new SubTaskSplit("st-2", Duration.ofMinutes(15))), stored.splits());
        assertNull(stored.correctsId());
        // Elapsed is derived from the event-derived window, never
        // supplied by the user.
        assertEquals(Duration.ofMinutes(45),
                Duration.between(stored.windowStart(), stored.windowEnd()));
    }

    /**
     * Accepts an entry with no sub-task mapping: the splits list is
     * empty and the entry is stored like any other (FR-11).
     *
     * @since 1.0.0
     */
    @Test
    public void acceptsEntryWithoutSplits() throws Exception {
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")));
        final String entry = """
                {
                  "id": "entry-1",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "no mapping yet"
                }
                """;

        assertEquals(200, post(entry, "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
        assertTrue(all.response().get(0).splits().isEmpty());
    }

    /**
     * Accepts an entry with no notes: missing or null notes are treated
     * as an empty string per the HTTP contract, so a one-tap "in a
     * meeting" follow-up with nothing to say is stored like any other
     * entry (TODO item 65, FR-4).
     *
     * @since 1.0.0
     */
    @Test
    public void acceptsEntryWithoutNotes() throws Exception {
        // Two disjoint windows: each entry's window spans the events
        // after the previous entry's window end, so the second entry
        // needs its own events.
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")),
                event("evt-start-2", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:46:00Z")),
                event("evt-end-2", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T15:00:00Z")));

        // Notes omitted entirely.
        assertEquals(200, post("""
                {
                  "id": "entry-omitted",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago"
                }
                """, "test-api-key"));
        // Notes present but null.
        assertEquals(200, post("""
                {
                  "id": "entry-null",
                  "timestamp": "2026-12-07T15:00:00Z",
                  "zone": "America/Chicago",
                  "notes": null
                }
                """, "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(2, all.response().size());
        assertEquals("", all.response().get(0).notes());
        assertEquals("", all.response().get(1).notes());
    }

    /**
     * Derives the window from the stored presence events, not the wire:
     * the bounds are the min and max of the covering events, and events
     * after the entry timestamp are excluded (TODO item 18, FR-3,
     * PRD 5.3).
     *
     * @since 1.0.0
     */
    @Test
    public void derivesWindowFromStoredEvents() throws Exception {
        seedEvents(
                event("evt-early", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:05:00Z")),
                event("evt-late", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:40:00Z")),
                event("evt-after", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T16:00:00Z")));

        assertEquals(200, post(entryJson("entry-1", "morning focus"), "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
        assertEquals(Instant.parse("2026-12-07T14:05:00Z"),
                all.response().get(0).windowStart());
        assertEquals(Instant.parse("2026-12-07T14:40:00Z"),
                all.response().get(0).windowEnd());
    }

    /**
     * An entry with no stored events covering its span is rejected with
     * 400 and nothing is stored: the agent flushes events before
     * checking in rather than the service anchoring to bounds it cannot
     * trust (TODO item 18, PRD 5.3).
     *
     * @since 1.0.0
     */
    @Test
    public void rejectsEntryWithoutCoveringEvents() throws Exception {
        assertEquals(400, post(entryJson("entry-1", "no events yet"), "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertTrue(all.response().isEmpty());
    }

    /**
     * A correction appends a new entry referencing the original id and
     * reusing the original's already-derived window; the original is
     * untouched (FR-6).
     *
     * @since 1.0.0
     */
    @Test
    public void correctionAppendsNewEntryReferencingOriginal() throws Exception {
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")));

        assertEquals(200, post("""
                {
                  "id": "entry-1",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "wrong task attribution",
                  "splits": [{"subTaskId": "st-1", "minutes": 45}]
                }
                """, "test-api-key"));

        assertEquals(200, post("""
                {
                  "id": "entry-2",
                  "timestamp": "2026-12-07T15:10:00Z",
                  "zone": "America/Chicago",
                  "notes": "actually st-2 all window",
                  "splits": [{"subTaskId": "st-2", "minutes": 45}],
                  "correctsId": "entry-1"
                }
                """, "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(2, all.response().size());
        // Append order is preserved; the original still says st-1.
        assertEquals("entry-1", all.response().get(0).id());
        assertEquals(List.of(new SubTaskSplit("st-1", Duration.ofMinutes(45))),
                all.response().get(0).splits());
        assertNull(all.response().get(0).correctsId());
        assertEquals("entry-2", all.response().get(1).id());
        assertEquals("entry-1", all.response().get(1).correctsId());
        // The correction reuses the original's event-derived window.
        assertEquals(all.response().get(0).windowStart(),
                all.response().get(1).windowStart());
        assertEquals(all.response().get(0).windowEnd(),
                all.response().get(1).windowEnd());
    }

    /**
     * A correction referencing an unknown id is rejected with 400: the
     * window cannot be derived without a target (TODO item 18, FR-6).
     *
     * @since 1.0.0
     */
    @Test
    public void rejectsCorrectionWithUnknownTarget() throws Exception {
        assertEquals(400, post("""
                {
                  "id": "entry-2",
                  "timestamp": "2026-12-07T15:10:00Z",
                  "zone": "America/Chicago",
                  "notes": "orphan correction",
                  "correctsId": "entry-missing"
                }
                """, "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertTrue(all.response().isEmpty());
    }

    /**
     * Replaying the same entry is a silent no-op: ids already stored
     * are not appended again, so offline flushes never double-count
     * (FR-12).
     *
     * @since 1.0.0
     */
    @Test
    public void replayingSameEntryTwiceIsDeduplicated() throws Exception {
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")));
        final String entry = """
                {
                  "id": "entry-1",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "morning focus"
                }
                """;

        assertEquals(200, post(entry, "test-api-key"));
        assertEquals(200, post(entry, "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
    }

    /**
     * Requests without a valid API key are rejected with 401 before the
     * handler runs.
     *
     * @since 1.0.0
     */
    @Test
    public void requiresApiKey() throws Exception {
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")));
        final String entry = """
                {
                  "id": "entry-1",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "morning focus"
                }
                """;

        assertEquals(401, post(entry, null));
        assertEquals(401, post(entry, "wrong-key"));
        assertEquals(200, post(entry, "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
    }

    /**
     * Any method other than POST is rejected with 405 before the body
     * is read or parsed: a GET no longer reaches the parser and gets a
     * 400. The response carries the contract's {@code Allow} header
     * and an empty body, and authentication still runs first.
     *
     * @since 1.0.0
     */
    @Test
    public void rejectsNonPostMethodWith405() throws Exception {
        // Authentication precedes the method check.
        assertEquals(401, get(null).statusCode());

        final HttpResponse<String> response = get("test-api-key");
        assertEquals(405, response.statusCode());
        assertEquals("POST", response.headers().firstValue("Allow").orElse(""));
        assertEquals("", response.body());

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertTrue(all.response().isEmpty());
    }

    /**
     * A body that fails to parse or validate is rejected with 400 and
     * nothing is stored — including a user-supplied elapsed field and
     * agent-reported window bounds, which the wire shape does not accept
     * (FR-3, PRD 5.3).
     *
     * @since 1.0.0
     */
    @Test
    public void rejectsMalformedEntry() throws Exception {
        assertEquals(400, post("not json", "test-api-key"));
        assertEquals(400, post("""
                {
                  "id": "entry-1",
                  "timestamp": "yesterday-ish",
                  "zone": "America/Chicago",
                  "notes": "bad timestamp"
                }
                """, "test-api-key"));
        // Elapsed must derive from the window, never come from the wire.
        assertEquals(400, post("""
                {
                  "id": "entry-1",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "user-supplied elapsed",
                  "elapsedMinutes": 45
                }
                """, "test-api-key"));
        // Window bounds must derive from stored events, never come from
        // the wire.
        assertEquals(400, post("""
                {
                  "id": "entry-1",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "agent-reported window bounds",
                  "windowStart": "2026-12-07T14:00:00Z",
                  "windowEnd": "2026-12-07T14:45:00Z"
                }
                """, "test-api-key"));
        assertEquals(400, post("""
                {
                  "id": "entry-1",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "negative split",
                  "splits": [{"subTaskId": "st-1", "minutes": -5}]
                }
                """, "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertTrue(all.response().isEmpty());
    }

    /**
     * An entry future-dated beyond the tolerated clock skew is rejected
     * with 400 and nothing is stored (PRD 5.3).
     *
     * @since 1.0.0
     */
    @Test
    public void rejectsEntryBeyondClockSkew() throws Exception {
        // Fixed Studio clock: anything after 2026-12-07T15:00:00Z + 5 min
        // of tolerated skew is agent-clock skew.
        final HeedStoreGraph skewed = HeedStoreFactory.create(false, null);
        final CheckInEntryStore skewedStore = skewed.entries();
        final PresenceEventStore skewedEvents = skewed.presenceEvents();
        assertTrue(skewedEvents.append(event("evt-1", PresenceEventType.ACTIVE,
                Instant.parse("2026-12-07T14:30:00Z"))).wasNoError());
        final ExceptionalResponse<HttpAdapter> started = HttpAdapter.start(new HeedConfig(
                InetAddress.getLoopbackAddress(),
                0,
                WorkingHours.defaults(),
                HeedConfig.DEFAULT_OLLAMA_URL,
                "test-api-key",
                HeedConfig.DEFAULT_IDLE_THRESHOLD,
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                HeedConfig.DEFAULT_INPUT_LULL));
        assertTrue(started.wasNoError());
        final HttpAdapter skewedAdapter = started.response();
        skewedAdapter.createContext("/entries", new CheckInEntriesEndpoint(skewedStore,
                skewedEvents,
                Clock.fixed(Instant.parse("2026-12-07T15:00:00Z"), ZoneOffset.UTC),
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                new OllamaClient(ollama.url(), "test-model", OLLAMA_TIMEOUT)));
        try {
            // timestamp beyond now + maxClockSkew.
            assertEquals(400, postTo(skewedAdapter, """
                    {
                      "id": "entry-skew",
                      "timestamp": "2026-12-07T15:06:00Z",
                      "zone": "America/Chicago",
                      "notes": "agent clock ahead"
                    }
                    """, "test-api-key"));
            // Within tolerance: accepted, window derived from the event.
            assertEquals(200, postTo(skewedAdapter, """
                    {
                      "id": "entry-ok",
                      "timestamp": "2026-12-07T15:04:00Z",
                      "zone": "America/Chicago",
                      "notes": "within tolerance"
                    }
                    """, "test-api-key"));

            final ExceptionalResponse<List<CheckInEntry>> all = skewedStore.findAll();
            assertTrue(all.wasNoError());
            assertEquals(1, all.response().size());
            assertEquals("entry-ok", all.response().get(0).id());
            assertEquals(Instant.parse("2026-12-07T14:30:00Z"),
                    all.response().get(0).windowStart());
            assertEquals(Instant.parse("2026-12-07T14:30:00Z"),
                    all.response().get(0).windowEnd());
        } finally {
            skewedAdapter.close();
        }
    }

    /**
     * A healthy Ollama whose reply is a JSON object stores the entry
     * parsed (FR-4).
     *
     * @since 1.0.0
     */
    @Test
    public void healthyOllamaStoresEntryParsed() throws Exception {
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")));
        assertEquals(200, post(entryJson("entry-parsed", "morning focus"), "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
        assertEquals("morning focus", all.response().get(0).notes());
        assertTrue(all.response().get(0).parsed());
    }

    /**
     * A degraded Ollama whose reply is not a JSON object stores the raw
     * text with parsed false, never dropping the entry (FR-4).
     *
     * @since 1.0.0
     */
    @Test
    public void degradedOllamaStoresEntryUnparsed() throws Exception {
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")));
        final StubOllama degraded = StubOllama.start(StubOllama.Mode.DEGRADED);
        extras.add(degraded);
        final HttpAdapter degradedAdapter = adapterOver(
                new OllamaClient(degraded.url(), "test-model", OLLAMA_TIMEOUT));
        extras.add(degradedAdapter);

        assertEquals(200, postTo(degradedAdapter,
                entryJson("entry-degraded", "chatty reply"), "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
        assertEquals("chatty reply", all.response().get(0).notes());
        assertEquals(false, all.response().get(0).parsed());
    }

    /**
     * A down Ollama still accepts the entry: the raw text is stored
     * with parsed false for the re-parse sweep (FR-4, FR-5).
     *
     * @since 1.0.0
     */
    @Test
    public void downOllamaStillAcceptsEntryUnparsed() throws Exception {
        seedEvents(
                event("evt-start", PresenceEventType.ACTIVE,
                        Instant.parse("2026-12-07T14:00:00Z")),
                event("evt-end", PresenceEventType.LOCKED,
                        Instant.parse("2026-12-07T14:45:00Z")));
        final StubOllama down = StubOllama.down();
        final HttpAdapter downAdapter = adapterOver(
                new OllamaClient(down.url(), "test-model", OLLAMA_TIMEOUT));
        extras.add(downAdapter);

        assertEquals(200, postTo(downAdapter,
                entryJson("entry-down", "offline answer"), "test-api-key"));

        final ExceptionalResponse<List<CheckInEntry>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
        assertEquals("offline answer", all.response().get(0).notes());
        assertEquals(false, all.response().get(0).parsed());
    }

    /**
     * {@code GET /entries?day=} returns persisted entries for that day
     * newest-first with ISO-8601 timestamps, numeric split minutes,
     * window bounds, zone, parsed flag, and nullable correctsId,
     * excluding entries from other days (issue #22).
     *
     * @since 1.1.0
     */
    @Test
    public void getDayReturnsPersistedEntriesWithSplitsAndExcludesOtherDays() throws Exception {
        assertTrue(store.append(new CheckInEntry(
                "entry-1",
                Instant.parse("2026-12-07T14:45:00Z"),
                ZONE,
                "split across focus and reviews",
                Instant.parse("2026-12-07T14:00:00Z"),
                Instant.parse("2026-12-07T14:45:00Z"),
                List.of(
                        new SubTaskSplit("st-1", Duration.ofMinutes(30)),
                        new SubTaskSplit("st-2", Duration.ofMinutes(15))),
                null,
                true)).wasNoError());
        assertTrue(store.append(new CheckInEntry(
                "entry-2",
                Instant.parse("2026-12-07T15:30:00Z"),
                ZONE,
                "correction note",
                Instant.parse("2026-12-07T14:00:00Z"),
                Instant.parse("2026-12-07T14:45:00Z"),
                List.of(),
                "entry-1",
                false)).wasNoError());
        assertTrue(store.append(new CheckInEntry(
                "entry-other-day",
                Instant.parse("2026-12-08T14:00:00Z"),
                ZONE,
                "next day work",
                Instant.parse("2026-12-08T13:15:00Z"),
                Instant.parse("2026-12-08T14:00:00Z"),
                List.of(),
                null,
                true)).wasNoError());

        final HttpResponse<String> response = getDay("2026-12-07", "test-api-key");
        assertEquals(200, response.statusCode());
        assertEquals("application/json",
                response.headers().firstValue("Content-Type").orElse(""));

        final JsonNode body = MAPPER.readTree(response.body());
        assertTrue(body.isArray());
        assertEquals(2, body.size());

        // Newest first.
        final JsonNode newer = body.get(0);
        assertEquals("entry-2", newer.get("id").asText());
        assertEquals("2026-12-07T15:30:00Z", newer.get("timestamp").asText());
        assertEquals("correction note", newer.get("notes").asText());
        assertEquals("2026-12-07T14:00:00Z", newer.get("windowStart").asText());
        assertEquals("2026-12-07T14:45:00Z", newer.get("windowEnd").asText());
        assertEquals("America/Chicago", newer.get("zone").asText());
        assertEquals(0, newer.get("splits").size());
        assertEquals("entry-1", newer.get("correctsId").asText());
        assertFalse(newer.get("parsed").asBoolean());

        final JsonNode older = body.get(1);
        assertEquals("entry-1", older.get("id").asText());
        assertEquals("2026-12-07T14:45:00Z", older.get("timestamp").asText());
        assertEquals("split across focus and reviews", older.get("notes").asText());
        assertEquals("2026-12-07T14:00:00Z", older.get("windowStart").asText());
        assertEquals("2026-12-07T14:45:00Z", older.get("windowEnd").asText());
        assertEquals("America/Chicago", older.get("zone").asText());
        assertEquals(2, older.get("splits").size());
        assertEquals("st-1", older.get("splits").get(0).get("subTaskId").asText());
        assertEquals(30L, older.get("splits").get(0).get("minutes").asLong());
        assertEquals("st-2", older.get("splits").get(1).get("subTaskId").asText());
        assertEquals(15L, older.get("splits").get(1).get("minutes").asLong());
        assertFalse(older.has("correctsId"));
        assertTrue(older.get("parsed").asBoolean());
    }

    /**
     * {@code GET /entries?day=today} resolves the day against the
     * configured clock and display zone (issue #22).
     *
     * @since 1.1.0
     */
    @Test
    public void getDayTodayResolvesAgainstClock() throws Exception {
        assertTrue(store.append(new CheckInEntry(
                "entry-today",
                Instant.parse("2027-01-01T12:00:00Z"),
                ZONE,
                "new year work",
                Instant.parse("2027-01-01T11:15:00Z"),
                Instant.parse("2027-01-01T12:00:00Z"),
                List.of(new SubTaskSplit("SP-1", Duration.ofMinutes(45))),
                null,
                true)).wasNoError());
        assertTrue(store.append(new CheckInEntry(
                "entry-yesterday",
                Instant.parse("2026-12-31T23:00:00Z"),
                ZONE,
                "previous day",
                Instant.parse("2026-12-31T22:15:00Z"),
                Instant.parse("2026-12-31T23:00:00Z"),
                List.of(),
                null,
                true)).wasNoError());

        final HttpResponse<String> response = getDay("today", "test-api-key");
        assertEquals(200, response.statusCode());
        final JsonNode body = MAPPER.readTree(response.body());
        assertEquals(1, body.size());
        assertEquals("entry-today", body.get(0).get("id").asText());
    }

    /**
     * Malformed {@code day} query values are rejected with 400 (issue #22).
     *
     * @since 1.1.0
     */
    @Test
    public void getDayRejectsMalformedDayWith400() throws Exception {
        assertEquals(400, getDay("not-a-date", "test-api-key").statusCode());
        assertEquals(400, getDay("", "test-api-key").statusCode());
    }

    /**
     * {@code GET /entries?day=} requires a valid API key before the
     * handler runs (issue #22).
     *
     * @since 1.1.0
     */
    @Test
    public void getDayRequiresApiKey() throws Exception {
        assertEquals(401, getDay("2026-12-07", null).statusCode());
        assertEquals(401, getDay("2026-12-07", "wrong-key").statusCode());
    }

    private static PresenceEvent event(final String id, final PresenceEventType type,
            final Instant timestamp) {
        return new PresenceEvent(id, type, timestamp, ZONE);
    }

    private void seedEvents(final PresenceEvent... seeded) {
        for (final PresenceEvent event : seeded) {
            assertTrue(eventStore.append(event).wasNoError());
        }
    }

    private HttpAdapter adapterOver(final OllamaClient ollamaClient) {
        final ExceptionalResponse<HttpAdapter> started = HttpAdapter.start(new HeedConfig(
                InetAddress.getLoopbackAddress(),
                0,
                WorkingHours.defaults(),
                HeedConfig.DEFAULT_OLLAMA_URL,
                "test-api-key",
                HeedConfig.DEFAULT_IDLE_THRESHOLD,
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                HeedConfig.DEFAULT_INPUT_LULL));
        assertTrue(started.wasNoError());
        final HttpAdapter target = started.response();
        target.createContext("/entries", new CheckInEntriesEndpoint(store, eventStore,
                Clock.fixed(Instant.parse("2027-01-01T00:00:00Z"), ZoneOffset.UTC),
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW, ollamaClient));
        return target;
    }

    private static String entryJson(final String id, final String notes) {
        return """
                {
                  "id": "%s",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago",
                  "notes": "%s"
                }
                """.formatted(id, notes);
    }

    private int post(final String body, final String apiKey) throws Exception {
        return postTo(adapter, body, apiKey);
    }

    private int postTo(final HttpAdapter target, final String body, final String apiKey)
            throws Exception {
        final HttpRequest.Builder builder = HttpRequest.newBuilder(URI.create(
                "http://" + target.address().getHostString()
                        + ":" + target.address().getPort() + "/entries"))
                .POST(HttpRequest.BodyPublishers.ofString(body));
        if (Objects.nonNull(apiKey)) {
            builder.header(ApiKeys.HEADER, apiKey);
        }
        final HttpResponse<Void> response = HttpClient.newHttpClient()
                .send(builder.build(), HttpResponse.BodyHandlers.discarding());
        return response.statusCode();
    }

    private HttpResponse<String> get(final String apiKey) throws Exception {
        final HttpRequest.Builder builder = HttpRequest.newBuilder(URI.create(
                "http://" + adapter.address().getHostString()
                        + ":" + adapter.address().getPort() + "/entries"))
                .GET();
        if (Objects.nonNull(apiKey)) {
            builder.header(ApiKeys.HEADER, apiKey);
        }
        return HttpClient.newHttpClient()
                .send(builder.build(), HttpResponse.BodyHandlers.ofString());
    }

    private HttpResponse<String> getDay(final String day, final String apiKey) throws Exception {
        final HttpRequest.Builder builder = HttpRequest.newBuilder(URI.create(
                "http://" + adapter.address().getHostString()
                        + ":" + adapter.address().getPort() + "/entries?day=" + day))
                .GET();
        if (Objects.nonNull(apiKey)) {
            builder.header(ApiKeys.HEADER, apiKey);
        }
        return HttpClient.newHttpClient()
                .send(builder.build(), HttpResponse.BodyHandlers.ofString());
    }
}
