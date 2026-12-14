package org.dempsay.heed;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;

import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.util.Objects;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;
import org.junit.Test;

import org.dempsay.heed.api.WorkingHours;
import org.dempsay.heed.core.config.HeedConfig;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;

/**
 * Tests for {@link HttpAdapter}.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public class HttpAdapterTest {

    @Test
    public void startsOnConfiguredAddressAndStopsCleanly() throws Exception {
        final HeedConfig config = new HeedConfig(
                InetAddress.getLoopbackAddress(),
                0,
                WorkingHours.defaults(),
                HeedConfig.DEFAULT_OLLAMA_URL,
                "test-api-key",
                HeedConfig.DEFAULT_IDLE_THRESHOLD,
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                HeedConfig.DEFAULT_INPUT_LULL);

        final ExceptionalResponse<HttpAdapter> response = HttpAdapter.start(config);
        assertTrue(response.wasNoError());

        final HttpAdapter adapter = response.response();
        final InetSocketAddress bound = adapter.address();
        assertTrue(bound.getAddress().isLoopbackAddress());
        assertFalse(bound.getAddress().isAnyLocalAddress());

        adapter.close();

        // A clean stop releases the listening socket: the same address can be rebound.
        final HttpServer rebinder = HttpServer.create(bound, 0);
        rebinder.stop(0);
    }

    @Test
    public void rejectsWildcardBindAddress() throws Exception {
        assertThrows(IllegalArgumentException.class, () -> new HeedConfig(
                InetAddress.getByName("0.0.0.0"),
                8080,
                WorkingHours.defaults(),
                HeedConfig.DEFAULT_OLLAMA_URL,
                "test-api-key",
                HeedConfig.DEFAULT_IDLE_THRESHOLD,
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                HeedConfig.DEFAULT_INPUT_LULL));
    }

    @Test
    public void rejectsNegativeClockSkew() throws Exception {
        assertThrows(IllegalArgumentException.class, () -> new HeedConfig(
                InetAddress.getLoopbackAddress(),
                8080,
                WorkingHours.defaults(),
                HeedConfig.DEFAULT_OLLAMA_URL,
                "test-api-key",
                HeedConfig.DEFAULT_IDLE_THRESHOLD,
                Duration.ofMinutes(-1),
                HeedConfig.DEFAULT_INPUT_LULL));
    }

    @Test
    public void rejectsNegativeInputLull() throws Exception {
        assertThrows(IllegalArgumentException.class, () -> new HeedConfig(
                InetAddress.getLoopbackAddress(),
                8080,
                WorkingHours.defaults(),
                HeedConfig.DEFAULT_OLLAMA_URL,
                "test-api-key",
                HeedConfig.DEFAULT_IDLE_THRESHOLD,
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                Duration.ofSeconds(-1)));
    }

    @Test
    public void contextRequiresApiKey() throws Exception {
        final HttpAdapter adapter = startPingAdapter();
        final String url = pingUrl(adapter);

        // Missing key and wrong key are both rejected with 401.
        assertEquals(401, status(url, null));
        assertEquals(401, status(url, "wrong-key"));

        // The shared key is accepted.
        assertEquals(200, status(url, "test-api-key"));

        adapter.close();
    }

    @Test
    public void revokedAgentKeyIsRejected() throws Exception {
        final HttpAdapter adapter = startPingAdapter();
        final String url = pingUrl(adapter);

        adapter.apiKeys().issueAgentKey("agent-1", "agent-key");
        assertEquals(200, status(url, "agent-key"));

        assertTrue(adapter.apiKeys().revokeAgentKey("agent-1"));
        assertEquals(401, status(url, "agent-key"));
        // Revoking one agent key does not disturb the shared key.
        assertEquals(200, status(url, "test-api-key"));

        adapter.close();
    }

    @Test
    public void unauthenticatedContextGuardsHandlerExceptions() throws Exception {
        final HttpAdapter adapter = startPingAdapter();
        adapter.createUnauthenticatedContext("/boom", (final HttpExchange exchange) -> {
            throw new IllegalStateException("handler exploded");
        });
        final HttpRequest request = HttpRequest.newBuilder(URI.create(
                "http://" + adapter.address().getHostString()
                        + ":" + adapter.address().getPort() + "/boom"))
                .GET()
                .build();
        final HttpResponse<Void> response = HttpClient.newHttpClient()
                .send(request, HttpResponse.BodyHandlers.discarding());
        assertEquals(500, response.statusCode());
        adapter.close();
    }

    private static HttpAdapter startPingAdapter() {
        final ExceptionalResponse<HttpAdapter> response = HttpAdapter.start(new HeedConfig(
                InetAddress.getLoopbackAddress(),
                0,
                WorkingHours.defaults(),
                HeedConfig.DEFAULT_OLLAMA_URL,
                "test-api-key",
                HeedConfig.DEFAULT_IDLE_THRESHOLD,
                HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                HeedConfig.DEFAULT_INPUT_LULL));
        assertTrue(response.wasNoError());
        final HttpAdapter adapter = response.response();
        adapter.createContext("/ping", (final HttpExchange exchange) -> {
            exchange.sendResponseHeaders(200, -1);
            exchange.close();
        });
        return adapter;
    }

    private static String pingUrl(final HttpAdapter adapter) {
        return "http://" + adapter.address().getHostString()
                + ":" + adapter.address().getPort() + "/ping";
    }

    private static int status(final String url, final String apiKey) throws Exception {
        final HttpRequest.Builder builder = HttpRequest.newBuilder(URI.create(url)).GET();
        if (Objects.nonNull(apiKey)) {
            builder.header(ApiKeys.HEADER, apiKey);
        }
        final HttpResponse<Void> response = HttpClient.newHttpClient()
                .send(builder.build(), HttpResponse.BodyHandlers.discarding());
        return response.statusCode();
    }
}
