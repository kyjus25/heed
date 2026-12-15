package org.dempsay.heed;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import java.net.InetAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Objects;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

import org.dempsay.heed.api.PromptReply;
import org.dempsay.heed.api.ReplyKind;
import org.dempsay.heed.api.WorkingHours;
import org.dempsay.heed.core.config.HeedConfig;
import org.dempsay.heed.core.port.PromptReplyStore;
import org.dempsay.heed.store.HeedStoreFactory;
import org.dempsay.heed.store.HeedStoreGraph;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;

/**
 * Tests for {@link PromptRepliesEndpoint}: one-tap replies accepted,
 * bad fields rejected, id dedup, and the central API-key enforcement
 * (TODO item 8, FR-2).
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public class PromptRepliesEndpointTest {

    private static final ZoneId ZONE = ZoneId.of("America/Chicago");

    private PromptReplyStore store;
    private HttpAdapter adapter;

    /**
     * Starts the adapter over a fresh in-memory reply store.
     *
     * @since 1.0.0
     */
    @Before
    public void setUp() {
        final HeedStoreGraph stores = HeedStoreFactory.create(false, null);
        store = stores.replies();
        // Fixed clock well after the fixture timestamps so the skew guard
        // does not reject them; the skew test uses its own adapter.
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
        adapter.createContext("/replies", new PromptRepliesEndpoint(store,
                Clock.fixed(Instant.parse("2027-01-01T00:00:00Z"), ZoneOffset.UTC),
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW));
    }

    /**
     * Stops the adapter after each test.
     *
     * @since 1.0.0
     */
    @After
    public void tearDown() {
        adapter.close();
    }

    /**
     * Accepts a snooze-15 reply; the stored reply round-trips through
     * the port (FR-2).
     *
     * @since 1.0.0
     */
    @Test
    public void acceptsSnoozeReply() throws Exception {
        final String reply = """
                {
                  "id": "reply-1",
                  "kind": "snooze-15",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago"
                }
                """;

        assertEquals(200, post(reply, "test-api-key"));

        final ExceptionalResponse<List<PromptReply>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
        final PromptReply stored = all.response().get(0);
        assertEquals("reply-1", stored.id());
        assertEquals(ReplyKind.SNOOZE_15, stored.kind());
        assertEquals(Instant.parse("2026-12-07T14:45:00Z"), stored.timestamp());
        assertEquals(ZONE, stored.zone());
    }

    /**
     * Accepts an in-a-meeting reply; the stored reply round-trips
     * through the port (FR-2).
     *
     * @since 1.0.0
     */
    @Test
    public void acceptsInAMeetingReply() throws Exception {
        assertEquals(200, post("""
                {
                  "id": "reply-2",
                  "kind": "in-a-meeting",
                   "durationMinutes": 45,
                  "timestamp": "2026-12-07T15:10:00Z",
                  "zone": "America/Chicago"
                }
                """, "test-api-key"));

        final ExceptionalResponse<List<PromptReply>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
        assertEquals(ReplyKind.IN_A_MEETING, all.response().get(0).kind());
    }

    /**
     * Requests without a valid API key are rejected with 401 before the
     * handler runs.
     *
     * @since 1.0.0
     */
    @Test
    public void requiresApiKey() throws Exception {
        final String reply = """
                {
                  "id": "reply-1",
                  "kind": "snooze-15",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago"
                }
                """;

        assertEquals(401, post(reply, null));
        assertEquals(401, post(reply, "wrong-key"));
        assertEquals(200, post(reply, "test-api-key"));

        final ExceptionalResponse<List<PromptReply>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
    }

    /**
     * A body that fails to parse or validate is rejected with 400 and
     * nothing is stored — including an unknown reply kind and a
     * bad timestamp or zone (FR-2).
     *
     * @since 1.0.0
     */
    @Test
    public void rejectsMalformedReply() throws Exception {
        assertEquals(400, post("not json", "test-api-key"));
        assertEquals(400, post("""
                {
                  "id": "reply-1",
                  "kind": "take-a-vacation",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago"
                }
                """, "test-api-key"));
        assertEquals(400, post("""
                {
                  "id": "reply-1",
                  "kind": "snooze-15",
                  "timestamp": "yesterday-ish",
                  "zone": "America/Chicago"
                }
                """, "test-api-key"));
        assertEquals(400, post("""
                {
                  "id": "reply-1",
                  "kind": "snooze-15",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "Mars/Olympus_Mons"
                }
                """, "test-api-key"));

        final ExceptionalResponse<List<PromptReply>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertTrue(all.response().isEmpty());
    }

    /**
     * Replaying the same reply is a silent no-op: ids already stored
     * are not appended again, so offline retries never double-count
     * (FR-2).
     *
     * @since 1.0.0
     */
    @Test
    public void replayingSameReplyTwiceIsDeduplicated() throws Exception {
        final String reply = """
                {
                  "id": "reply-1",
                  "kind": "snooze-15",
                  "timestamp": "2026-12-07T14:45:00Z",
                  "zone": "America/Chicago"
                }
                """;

        assertEquals(200, post(reply, "test-api-key"));
        assertEquals(200, post(reply, "test-api-key"));

        final ExceptionalResponse<List<PromptReply>> all = store.findAll();
        assertTrue(all.wasNoError());
        assertEquals(1, all.response().size());
    }

    /**
     * A reply future-dated beyond the tolerated clock skew is rejected
     * with 400 and nothing is stored (PRD 5.3).
     *
     * @since 1.0.0
     */
    @Test
    public void rejectsReplyBeyondClockSkew() throws Exception {
        // Fixed Studio clock: anything after 2026-12-07T15:00:00Z + 5 min
        // of tolerated skew is agent-clock skew.
        final PromptReplyStore skewedStore =
                HeedStoreFactory.create(false, null).replies();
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
        skewedAdapter.createContext("/replies", new PromptRepliesEndpoint(skewedStore,
                Clock.fixed(Instant.parse("2026-12-07T15:00:00Z"), ZoneOffset.UTC),
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW));
        try {
            // Timestamp beyond now + maxClockSkew.
            assertEquals(400, postTo(skewedAdapter, """
                    {
                      "id": "reply-skew",
                      "kind": "snooze-15",
                      "timestamp": "2026-12-07T15:06:00Z",
                      "zone": "America/Chicago"
                    }
                    """, "test-api-key"));
            // Within tolerance: accepted.
            assertEquals(200, postTo(skewedAdapter, """
                    {
                      "id": "reply-ok",
                      "kind": "snooze-15",
                      "timestamp": "2026-12-07T15:04:00Z",
                      "zone": "America/Chicago"
                    }
                    """, "test-api-key"));

            final ExceptionalResponse<List<PromptReply>> all = skewedStore.findAll();
            assertTrue(all.wasNoError());
            assertEquals(1, all.response().size());
            assertEquals("reply-ok", all.response().get(0).id());
        } finally {
            skewedAdapter.close();
        }
    }

    private int post(final String body, final String apiKey) throws Exception {
        return postTo(adapter, body, apiKey);
    }

    private int postTo(final HttpAdapter target, final String body, final String apiKey)
            throws Exception {
        final HttpRequest.Builder builder = HttpRequest.newBuilder(URI.create(
                "http://" + target.address().getHostString()
                        + ":" + target.address().getPort() + "/replies"))
                .POST(HttpRequest.BodyPublishers.ofString(body));
        if (Objects.nonNull(apiKey)) {
            builder.header(ApiKeys.HEADER, apiKey);
        }
        final HttpResponse<Void> response = HttpClient.newHttpClient()
                .send(builder.build(), HttpResponse.BodyHandlers.discarding());
        return response.statusCode();
    }
}
