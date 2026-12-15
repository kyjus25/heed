package org.dempsay.heed;

import static org.junit.Assert.assertEquals;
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
import java.util.List;
import java.util.Objects;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

import org.dempsay.heed.api.CheckInEntry;
import org.dempsay.heed.api.SubTask;
import org.dempsay.heed.api.SubTaskSplit;
import org.dempsay.heed.api.WorkingHours;
import org.dempsay.heed.core.config.HeedConfig;
import org.dempsay.heed.core.port.CheckInEntryStore;
import org.dempsay.heed.core.port.MappingRecordStore;
import org.dempsay.heed.core.service.WeeklyRollup;
import org.dempsay.heed.store.HeedStoreFactory;
import org.dempsay.heed.store.HeedStoreGraph;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;

/**
 * Tests for {@link WeekEndpoint}: the {@code GET /week} JSON contract
 * and central API-key enforcement (TODO item 12, PRD 5.3).
 *
 * <p>The rollup clock is fixed mid-week — Wednesday 2026-12-09 — so
 * the current week is Monday 2026-12-07 through Sunday 2026-12-13 in
 * {@code America/Chicago}.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public class WeekEndpointTest {

    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final ZoneId ZONE = ZoneId.of("America/Chicago");

    private CheckInEntryStore entries;
    private MappingRecordStore mappings;
    private FakeSubTaskCatalog catalog;
    private HttpAdapter adapter;

    /**
     * Starts the adapter over a fresh in-memory rollup.
     *
     * @since 1.0.0
     */
    @Before
    public void setUp() {
        final HeedStoreGraph stores = HeedStoreFactory.create(false, null);
        entries = stores.entries();
        mappings = stores.mappings();
        catalog = new FakeSubTaskCatalog();
        final WeeklyRollup rollup = new WeeklyRollup(entries, mappings, catalog,
                WorkingHours.defaults(),
                Clock.fixed(Instant.parse("2026-12-09T15:00:00Z"),
                        ZoneOffset.UTC));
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
        adapter.createContext("/week", new WeekEndpoint(rollup, ZONE));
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
     * The response carries the week window, the planned sub-tasks with
     * recorded time, and unplanned minutes (TODO item 12).
     *
     * @since 1.0.0
     */
    @Test
    public void servesWeekRollupJson() throws Exception {
        catalog.seed(new SubTask("SP-1", "Design"));
        final Instant at = Instant.parse("2026-12-08T16:00:00Z");
        final ExceptionalResponse<CheckInEntry> appended = entries.append(
                new CheckInEntry("e1", at, ZONE, "",
                        at.minus(Duration.ofMinutes(60)), at,
                        List.of(new SubTaskSplit("SP-1", Duration.ofMinutes(60))),
                        null, true));
        assertTrue(appended.wasNoError());

        final HttpResponse<String> response = get("test-api-key");
        assertEquals(200, response.statusCode());

        final JsonNode body = MAPPER.readTree(response.body());
        assertEquals("2026-12-07", body.get("weekStart").asText());
        assertEquals("2026-12-13", body.get("weekEnd").asText());
        assertEquals("America/Chicago", body.get("displayZone").asText());
        assertEquals(0, body.get("unplannedMinutes").asInt());
        assertEquals(1, body.get("subTasks").size());
        final JsonNode subTask = body.get("subTasks").get(0);
        assertEquals("SP-1", subTask.get("subTaskId").asText());
        assertEquals("Design", subTask.get("subTaskTitle").asText());
        assertEquals(60, subTask.get("recordedMinutes").asInt());
    }

    /**
     * Requests without a valid API key are rejected with 401 before the
     * rollup runs (PRD 5.3).
     *
     * @since 1.0.0
     */
    @Test
    public void rejectsMissingOrWrongApiKey() throws Exception {
        assertEquals(401, get(null).statusCode());
        assertEquals(401, get("wrong-key").statusCode());
    }

    /**
     * A catalog read failure answers 500.
     *
     * @since 1.0.0
     */
    @Test
    public void catalogFailureAnswers500() throws Exception {
        catalog.fail();
        assertEquals(500, get("test-api-key").statusCode());
    }

    private HttpResponse<String> get(final String apiKey) throws Exception {
        final HttpRequest.Builder builder = HttpRequest.newBuilder(URI.create(
                "http://" + adapter.address().getHostString()
                        + ":" + adapter.address().getPort() + "/week"))
                .GET();
        if (Objects.nonNull(apiKey)) {
            builder.header(ApiKeys.HEADER, apiKey);
        }
        return HttpClient.newHttpClient()
                .send(builder.build(), HttpResponse.BodyHandlers.ofString());
    }
}