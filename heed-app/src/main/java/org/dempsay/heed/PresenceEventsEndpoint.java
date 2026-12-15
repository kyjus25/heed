package org.dempsay.heed;

import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.Objects;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;

import org.dempsay.heed.api.PresenceEvent;
import org.dempsay.heed.api.PresenceEventType;
import org.dempsay.heed.core.port.PresenceEventStore;
import org.dempsay.heed.core.service.DailySummarizer;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;
import org.dempsay.utils.exceptional.api.ExceptionalSupplier;

/**
 * Handles {@code POST /events}: batched machine-presence transitions
 * reported by the agent (PRD 5.3), and {@code GET /events?day=}:
 * authenticated read-only presence transitions for a single day in the
 * configured display zone, ordered chronologically ascending.
 *
 * <p>Any method other than POST — except {@code GET} carrying a
 * {@code day} query parameter ({@code today} or {@code yyyy-MM-dd}) —
 * is answered 405 with an {@code Allow: POST} header before the body is
 * read or parsed (HTTP contract).
 *
 * <p>Each event carries an agent-generated id; ids the store has
 * already seen are dropped silently, so offline retries never
 * double-count (FR-12). Events are accepted at any hour: presence
 * tracking is not bounded by working hours (FR-9).
 *
 * <p>Agent and Studio clocks are independent, so the endpoint applies a
 * clock-skew guard (PRD 5.3): an event whose timestamp is later than
 * {@code studioNow + maxClockSkew} means the agent clock has run ahead,
 * and the batch is rejected with 400 rather than silently accepted or
 * clamped.
 *
 * <p>An accepted batch containing an active event triggers the daily
 * summarization job (FR-11): the first active event of the day runs
 * the catch-up pass over previous days. The job is failure-isolated —
 * its outcome never changes the accepted batch's response.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public final class PresenceEventsEndpoint implements HttpHandler {

    private static final ObjectMapper MAPPER = new ObjectMapper();

    private static final System.Logger LOGGER = System.getLogger(
            PresenceEventsEndpoint.class.getName());

    private final PresenceEventStore store;
    private final Clock clock;
    private final Duration maxClockSkew;
    private final DailySummarizer summarizer;
    private final ZoneId displayZone;

    /**
     * Creates an endpoint persisting through the given store port and
     * using UTC as the display zone.
     *
     * @param store presence-event store to append through
     * @param clock clock supplying the current instant for the skew guard
     * @param maxClockSkew tolerated deviation between agent and Studio clocks
     * @param summarizer daily summary job the first active event of the
     *     day triggers (FR-11)
     * @since 1.0.0
     */
    public PresenceEventsEndpoint(final PresenceEventStore store,
            final Clock clock, final Duration maxClockSkew,
            final DailySummarizer summarizer) {
        this(store, clock, maxClockSkew, summarizer, ZoneId.of("UTC"));
    }

    /**
     * Creates an endpoint persisting through the given store port with
     * the given display zone for {@code GET /events?day=} queries.
     *
     * @param store presence-event store to append through
     * @param clock clock supplying the current instant for the skew guard
     * @param maxClockSkew tolerated deviation between agent and Studio clocks
     * @param summarizer daily summary job the first active event of the
     *     day triggers (FR-11)
     * @param displayZone zone used to resolve day queries
     * @since 1.1.0
     */
    public PresenceEventsEndpoint(final PresenceEventStore store,
            final Clock clock, final Duration maxClockSkew,
            final DailySummarizer summarizer, final ZoneId displayZone) {
        this.store = Objects.requireNonNull(store, "store");
        this.clock = Objects.requireNonNull(clock, "clock");
        this.maxClockSkew = Objects.requireNonNull(maxClockSkew, "maxClockSkew");
        this.summarizer = Objects.requireNonNull(summarizer, "summarizer");
        this.displayZone = Objects.requireNonNull(displayZone, "displayZone");
    }

    @Override
    public void handle(final HttpExchange exchange) throws IOException {
        if ("GET".equals(exchange.getRequestMethod())
                && Objects.nonNull(query(exchange, "day"))) {
            handleGet(exchange);
            return;
        }
        // Any method other than POST (except GET with a day parameter):
        // 405 with an Allow header, before the body is read or parsed
        // (HTTP contract).
        if (!"POST".equals(exchange.getRequestMethod())) {
            exchange.getResponseHeaders().set("Allow", "POST");
            send(exchange, 405);
            return;
        }
        final String body = new String(
                exchange.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
        final ExceptionalResponse<List<PresenceEvent>> parsed = parseBatch(body);
        if (parsed.wasError()) {
            send(exchange, 400);
            return;
        }
        if (isSkewed(parsed.response())) {
            send(exchange, 400);
            return;
        }
        if (!persist(parsed.response())) {
            send(exchange, 500);
            return;
        }
        if (hasActiveEvent(parsed.response())) {
            // The first active event of the day triggers the daily
            // summary job (FR-11); its outcome never changes the
            // accepted batch's response. The job runs inside an
            // ExceptionalSupplier so an unchecked failure escaping it
            // (e.g. a live Jira read) can never prevent send() below:
            // the JDK server would otherwise close the connection with
            // zero bytes and no response.
            ExceptionalSupplier.of(summarizer::summarize)
                    .with(error -> LOGGER.log(System.Logger.Level.WARNING,
                            "Daily summarization job failed", error))
                    .execute();
        }
        send(exchange, 200);
    }

    private void handleGet(final HttpExchange exchange) {
        final String requestedDay = query(exchange, "day");
        final ExceptionalResponse<LocalDate> parsedDay = "today".equals(requestedDay)
                ? ExceptionalResponse.success(LocalDate.now(clock.withZone(displayZone)))
                : ExceptionalSupplier.of(() -> LocalDate.parse(requestedDay)).execute();
        if (parsedDay.wasError()) {
            sendStatus(exchange, 400);
            return;
        }
        final LocalDate day = parsedDay.response();
        final ExceptionalResponse<List<PresenceEvent>> found = store.findAll();
        if (found.wasError()) {
            sendStatus(exchange, 500);
            return;
        }
        final List<PresenceEventWire> result = found.response().stream()
                .filter(event -> LocalDate.ofInstant(event.timestamp(), displayZone).equals(day))
                .sorted(Comparator.comparing(PresenceEvent::timestamp))
                .map(PresenceEventsEndpoint::fromEvent)
                .toList();
        final ExceptionalResponse<byte[]> body = ExceptionalSupplier.of(
                () -> MAPPER.writeValueAsBytes(result)).execute();
        if (body.wasError()) {
            sendStatus(exchange, 500);
            return;
        }
        send(exchange, 200, body.response());
    }

    private static String query(final HttpExchange exchange, final String name) {
        return exchange.getRequestURI().getQuery() == null ? null
                : Arrays.stream(exchange.getRequestURI().getQuery().split("&"))
                        .map(part -> part.split("=", 2))
                        .filter(part -> part.length == 2 && name.equals(part[0]))
                        .map(part -> part[1])
                        .findFirst().orElse(null);
    }

    private static PresenceEventWire fromEvent(final PresenceEvent event) {
        return new PresenceEventWire(
                event.id(),
                event.type().name().toLowerCase(Locale.ROOT),
                event.timestamp().toString(),
                event.zone().getId());
    }

    private static ExceptionalResponse<List<PresenceEvent>> parseBatch(final String body) {
        return ExceptionalSupplier.of(() -> MAPPER.readValue(body, PresenceEventWire[].class))
                .execute()
                .then(wires -> Arrays.stream(wires)
                        .map(PresenceEventsEndpoint::toEvent)
                        .toList());
    }

    private static PresenceEvent toEvent(final PresenceEventWire wire) {
        return new PresenceEvent(
                wire.id(),
                PresenceEventType.valueOf(wire.type().toUpperCase(Locale.ROOT)),
                Instant.parse(wire.timestamp()),
                ZoneId.of(wire.zone()));
    }

    /**
     * Returns whether any event in the batch is later than the Studio
     * clock plus the tolerated skew, meaning the agent clock has run
     * ahead (PRD 5.3).
     *
     * @param events parsed batch to check
     * @return true when any event is future-dated beyond the tolerance
     * @since 1.0.0
     */
    private boolean isSkewed(final List<PresenceEvent> events) {
        final Instant limit = clock.instant().plus(maxClockSkew);
        return events.stream().anyMatch(event -> event.timestamp().isAfter(limit));
    }

    private boolean persist(final List<PresenceEvent> events) {
        for (final PresenceEvent event : events) {
            final ExceptionalResponse<List<PresenceEvent>> known = store.findById(event.id());
            if (known.wasError()) {
                return false;
            }
            // A known id is a silent no-op so retries never double-count.
            // The check-then-append is not atomic: HttpServer's default
            // single-thread executor keeps retries sequential, but even a
            // racing duplicate cannot double-count, because Aether create
            // rejects an existing preferred id with a Conflict, so the
            // losing append fails the batch (500) rather than persisting
            // twice.
            if (known.response().isEmpty() && store.append(event).wasError()) {
                return false;
            }
        }
        return true;
    }

    /**
     * Returns whether the batch contains an active event, the trigger
     * for the daily summarization job (FR-11).
     *
     * @param events parsed batch to check
     * @return true when any event is active
     * @since 1.0.0
     */
    private static boolean hasActiveEvent(final List<PresenceEvent> events) {
        return events.stream().anyMatch(event -> event.type() == PresenceEventType.ACTIVE);
    }

    private static void sendStatus(final HttpExchange exchange, final int status) {
        ExceptionalSupplier.of(() -> {
            send(exchange, status);
            return Boolean.TRUE;
        }).with(error -> LOGGER.log(System.Logger.Level.WARNING,
                "Could not send events response " + status, error)).execute();
    }

    private static void send(final HttpExchange exchange, final int status, final byte[] body) {
        ExceptionalSupplier.of(() -> {
            exchange.getResponseHeaders().set("Content-Type", "application/json");
            exchange.sendResponseHeaders(status, body.length);
            try (OutputStream out = exchange.getResponseBody()) {
                out.write(body);
            }
            exchange.close();
            return Boolean.TRUE;
        }).with(error -> LOGGER.log(System.Logger.Level.WARNING,
                "Could not send events response " + status, error)).execute();
    }

    private static void send(final HttpExchange exchange, final int status) throws IOException {
        exchange.sendResponseHeaders(status, -1);
        exchange.close();
    }

    // Wire shape of one presence event; string fields so a bad value
    // fails parsing instead of binding half-converted, and a plain
    // ObjectMapper serializes without JavaTimeModule.
    record PresenceEventWire(String id, String type, String timestamp, String zone) {
    }
}
