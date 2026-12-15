package org.dempsay.heed;

import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.time.ZoneId;
import java.util.Objects;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;

import org.dempsay.utils.exceptional.api.ExceptionalResponse;
import org.dempsay.utils.exceptional.api.ExceptionalSupplier;

/**
 * Handles {@code GET /timeline}: serves the static, read-only day/week
 * timeline web page shell from the classpath resource
 * {@value #RESOURCE} (issue #23).
 *
 * <p>The served HTML carries no user data; every data fetch
 * ({@code /entries}, {@code /events}, {@code /week}) is authenticated
 * by the browser with the {@link ApiKeys#HEADER} header. Registered on
 * an unauthenticated context in {@link HeedLauncher}.
 *
 * <p>The service's configured display zone is injected into the served
 * shell by replacing {@value #DISPLAY_ZONE_PLACEHOLDER} so the browser
 * calculates calendar days, week boundaries, presence day-tracks, and
 * formatted timestamps in the same zone the backend uses for
 * {@code /entries?day=}, {@code /events?day=}, and {@code /week}.
 *
 * <p>Any method other than GET is answered 405 with an
 * {@code Allow: GET} header. Responses carry
 * {@code Content-Type: text/html; charset=utf-8} and
 * {@code Cache-Control: no-store}.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.1.0
 */
public final class TimelineEndpoint implements HttpHandler {

    /** Classpath location of the self-contained timeline HTML page. */
    static final String RESOURCE = "/timeline.html";

    /** Placeholder token in {@value #RESOURCE} replaced with the display zone id. */
    static final String DISPLAY_ZONE_PLACEHOLDER = "__HEED_DISPLAY_ZONE__";

    private static final System.Logger LOGGER = System.getLogger(
            TimelineEndpoint.class.getName());

    private final byte[] body;

    private TimelineEndpoint(final byte[] body) {
        this.body = body;
    }

    /**
     * Creates an endpoint serving {@value #RESOURCE} from the classpath
     * with the given display zone injected into the page shell.
     *
     * @param displayZone configured service display zone
     * @return response wrapping the endpoint, or a failure response when
     *     the classpath resource cannot be loaded
     * @since 1.1.0
     */
    public static ExceptionalResponse<TimelineEndpoint> create(final ZoneId displayZone) {
        return create(RESOURCE, displayZone);
    }

    static ExceptionalResponse<TimelineEndpoint> create(
            final String resourcePath, final ZoneId displayZone) {
        final String path = Objects.requireNonNull(resourcePath, "resourcePath");
        final ZoneId zone = Objects.requireNonNull(displayZone, "displayZone");
        final ExceptionalResponse<byte[]> loaded = load(path);
        if (loaded.wasError()) {
            return ExceptionalResponse.failure();
        }
        // Normalize ZoneOffset.UTC ("Z") to "UTC" so browser Intl.DateTimeFormat
        // always receives a valid IANA timeZone identifier.
        final String zoneId = "Z".equals(zone.getId()) ? "UTC" : zone.getId();
        final String template = new String(loaded.response(), StandardCharsets.UTF_8);
        final byte[] rendered = template
                .replace(DISPLAY_ZONE_PLACEHOLDER, zoneId)
                .getBytes(StandardCharsets.UTF_8);
        return ExceptionalResponse.success(new TimelineEndpoint(rendered));
    }

    @Override
    public void handle(final HttpExchange exchange) {
        if (!"GET".equals(exchange.getRequestMethod())) {
            exchange.getResponseHeaders().set("Allow", "GET");
            send(exchange, 405);
            return;
        }
        send(exchange, 200, body);
    }

    private static ExceptionalResponse<byte[]> load(final String path) {
        final InputStream stream = TimelineEndpoint.class.getResourceAsStream(path);
        if (Objects.isNull(stream)) {
            LOGGER.log(System.Logger.Level.ERROR,
                    "Timeline resource missing: " + path);
            return ExceptionalResponse.failure();
        }
        return ExceptionalSupplier.of(() -> {
            try (stream) {
                return stream.readAllBytes();
            }
        }).with(error -> LOGGER.log(System.Logger.Level.ERROR,
                "Timeline resource unreadable: " + path, error)).execute();
    }

    private static void send(final HttpExchange exchange, final int status) {
        ExceptionalSupplier.of(() -> {
            exchange.sendResponseHeaders(status, -1);
            exchange.close();
            return Boolean.TRUE;
        }).with(error -> LOGGER.log(System.Logger.Level.WARNING,
                "Could not send timeline response " + status, error)).execute();
    }

    private static void send(final HttpExchange exchange, final int status, final byte[] payload) {
        ExceptionalSupplier.of(() -> {
            exchange.getResponseHeaders().set("Content-Type", "text/html; charset=utf-8");
            exchange.getResponseHeaders().set("Cache-Control", "no-store");
            exchange.sendResponseHeaders(status, payload.length);
            try (OutputStream out = exchange.getResponseBody()) {
                out.write(payload);
            }
            exchange.close();
            return Boolean.TRUE;
        }).with(error -> LOGGER.log(System.Logger.Level.WARNING,
                "Could not send timeline response " + status, error)).execute();
    }
}
