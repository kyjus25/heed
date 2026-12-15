package org.dempsay.heed;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import java.net.InetAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.ZoneId;
import java.time.ZoneOffset;

import org.junit.After;
import org.junit.Before;
import org.junit.Test;

import org.dempsay.heed.api.WorkingHours;
import org.dempsay.heed.core.config.HeedConfig;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;

/**
 * Tests for {@link TimelineEndpoint}: serving the unauthenticated
 * static timeline shell, display-zone injection, resource-load error
 * handling, response headers, and rejecting non-GET methods with 405
 * (issue #23).
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.1.0
 */
public class TimelineEndpointTest {

    private static final ZoneId CHICAGO = ZoneId.of("America/Chicago");

    private HttpAdapter adapter;

    /**
     * Starts the adapter with {@link TimelineEndpoint} registered on
     * an unauthenticated context.
     *
     * @since 1.1.0
     */
    @Before
    public void setUp() {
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
        final ExceptionalResponse<TimelineEndpoint> endpoint = TimelineEndpoint.create(CHICAGO);
        assertTrue(endpoint.wasNoError());
        adapter.createUnauthenticatedContext("/timeline", endpoint.response());
    }

    /**
     * Stops the adapter after each test.
     *
     * @since 1.1.0
     */
    @After
    public void tearDown() {
        adapter.close();
    }

    /**
     * {@code GET /timeline} returns 200 without an API key, serves
     * UTF-8 HTML with {@code Cache-Control: no-store}, injects the
     * configured display zone (replacing the placeholder), includes the
     * API-key form marker, and carries no persisted entry data.
     *
     * @since 1.1.0
     */
    @Test
    public void servesUnauthenticatedTimelineShell() throws Exception {
        final HttpRequest request = HttpRequest.newBuilder(uri("/timeline")).GET().build();
        final HttpResponse<String> response = HttpClient.newHttpClient()
                .send(request, HttpResponse.BodyHandlers.ofString());

        assertEquals(200, response.statusCode());
        assertEquals("text/html; charset=utf-8",
                response.headers().firstValue("Content-Type").orElse(""));
        assertEquals("no-store",
                response.headers().firstValue("Cache-Control").orElse(""));

        final String body = response.body();
        assertTrue(body.contains("id=\"api-key-form\""));
        assertTrue(body.contains("id=\"api-key-input\""));
        assertTrue(body.contains("heedApiKey"));
        assertTrue(body.contains("X-Heed-Api-Key"));
        assertTrue(body.contains("name=\"heed-display-zone\" content=\"America/Chicago\""));
        assertFalse(body.contains(TimelineEndpoint.DISPLAY_ZONE_PLACEHOLDER));
        assertFalse(body.contains("test-api-key"));
    }

    /**
     * Injects whatever display zone the endpoint is created with and
     * leaves no unreplaced placeholder token in the served HTML.
     *
     * @since 1.1.0
     */
    @Test
    public void injectsConfiguredDisplayZone() throws Exception {
        final ExceptionalResponse<TimelineEndpoint> berlin =
                TimelineEndpoint.create(ZoneId.of("Europe/Berlin"));
        assertTrue(berlin.wasNoError());
        adapter.createUnauthenticatedContext("/timeline-berlin", berlin.response());

        final HttpRequest request = HttpRequest.newBuilder(uri("/timeline-berlin")).GET().build();
        final HttpResponse<String> response = HttpClient.newHttpClient()
                .send(request, HttpResponse.BodyHandlers.ofString());

        assertEquals(200, response.statusCode());
        final String body = response.body();
        assertTrue(body.contains("name=\"heed-display-zone\" content=\"Europe/Berlin\""));
        assertFalse(body.contains(TimelineEndpoint.DISPLAY_ZONE_PLACEHOLDER));
    }

    /**
     * Normalizes {@link ZoneOffset#UTC} ({@code "Z"}) to {@code "UTC"}
     * so browser {@code Intl.DateTimeFormat} receives a valid IANA zone.
     *
     * @since 1.1.0
     */
    @Test
    public void normalizesUtcOffsetZoneId() throws Exception {
        final ExceptionalResponse<TimelineEndpoint> utc =
                TimelineEndpoint.create(ZoneOffset.UTC);
        assertTrue(utc.wasNoError());
        adapter.createUnauthenticatedContext("/timeline-utc", utc.response());

        final HttpRequest request = HttpRequest.newBuilder(uri("/timeline-utc")).GET().build();
        final HttpResponse<String> response = HttpClient.newHttpClient()
                .send(request, HttpResponse.BodyHandlers.ofString());

        assertEquals(200, response.statusCode());
        final String body = response.body();
        assertTrue(body.contains("name=\"heed-display-zone\" content=\"UTC\""));
        assertFalse(body.contains(TimelineEndpoint.DISPLAY_ZONE_PLACEHOLDER));
    }

    /**
     * A missing classpath resource is surfaced as an error
     * {@link ExceptionalResponse} rather than throwing.
     *
     * @since 1.1.0
     */
    @Test
    public void returnsErrorWhenResourceMissing() {
        final ExceptionalResponse<TimelineEndpoint> missing =
                TimelineEndpoint.create("/no-such-timeline.html", CHICAGO);
        assertTrue(missing.wasError());
    }

    /**
     * Non-GET methods are rejected with 405 and {@code Allow: GET}.
     *
     * @since 1.1.0
     */
    @Test
    public void rejectsPostWith405() throws Exception {
        final HttpRequest request = HttpRequest.newBuilder(uri("/timeline"))
                .POST(HttpRequest.BodyPublishers.ofString("{}"))
                .build();
        final HttpResponse<String> response = HttpClient.newHttpClient()
                .send(request, HttpResponse.BodyHandlers.ofString());

        assertEquals(405, response.statusCode());
        assertEquals("GET", response.headers().firstValue("Allow").orElse(""));
        assertEquals("", response.body());
    }

    private URI uri(final String path) {
        return URI.create("http://" + adapter.address().getHostString()
                + ":" + adapter.address().getPort() + path);
    }
}
