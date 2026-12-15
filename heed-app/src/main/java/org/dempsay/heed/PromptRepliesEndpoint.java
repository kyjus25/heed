package org.dempsay.heed;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.util.List;
import java.util.Objects;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;

import org.dempsay.heed.api.PromptReply;
import org.dempsay.heed.api.ReplyKind;
import org.dempsay.heed.core.port.PromptReplyStore;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;
import org.dempsay.utils.exceptional.api.ExceptionalSupplier;

/**
 * Handles {@code POST /replies}: a one-tap reply posted by the agent
 * (FR-2).
 *
 * <p>A reply replaces a typed check-in with a single tap: {@code
 * snooze-15} suppresses all prompts for 15 minutes, and {@code
 * in-a-meeting} holds scheduled check-in prompts until the next check-in
 * entry is posted. Ids the store has already seen are dropped silently,
 * so offline retries never double-count.
 *
 * <p>Agent and Studio clocks are independent, so the endpoint applies a
 * clock-skew guard (PRD 5.3): a reply whose timestamp is later than
 * {@code studioNow + maxClockSkew} means the agent clock has run ahead,
 * and the reply is rejected with 400 rather than silently accepted or
 * clamped.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public final class PromptRepliesEndpoint implements HttpHandler {

    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final PromptReplyStore store;
    private final Clock clock;
    private final Duration maxClockSkew;

    /**
     * Creates an endpoint persisting through the given store port.
     *
     * @param store one-tap reply store to append through
     * @param clock clock supplying the current instant for the skew guard
     * @param maxClockSkew tolerated deviation between agent and Studio clocks
     * @since 1.0.0
     */
    public PromptRepliesEndpoint(final PromptReplyStore store,
            final Clock clock, final Duration maxClockSkew) {
        this.store = Objects.requireNonNull(store, "store");
        this.clock = Objects.requireNonNull(clock, "clock");
        this.maxClockSkew = Objects.requireNonNull(maxClockSkew, "maxClockSkew");
    }

    @Override
    public void handle(final HttpExchange exchange) throws IOException {
        final String body = new String(
                exchange.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
        final ExceptionalResponse<PromptReply> parsed = parseReply(body);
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
        send(exchange, 200);
    }

    private static ExceptionalResponse<PromptReply> parseReply(final String body) {
        return ExceptionalSupplier.of(() -> toReply(MAPPER.readValue(body, ReplyWire.class)))
                .execute();
    }

    private static PromptReply toReply(final ReplyWire wire) {
        return new PromptReply(
                wire.id(),
                ReplyKind.fromWire(wire.kind()),
                wire.durationMinutes(),
                Instant.parse(wire.timestamp()),
                ZoneId.of(wire.zone()));
    }

    /**
     * Returns whether the reply's timestamp is later than the Studio clock
     * plus the tolerated skew, meaning the agent clock has run ahead
     * (PRD 5.3).
     *
     * @param reply parsed reply to check
     * @return true when the reply is future-dated beyond the tolerance
     * @since 1.0.0
     */
    private boolean isSkewed(final PromptReply reply) {
        final Instant limit = clock.instant().plus(maxClockSkew);
        return reply.timestamp().isAfter(limit);
    }

    private boolean persist(final PromptReply reply) {
        final ExceptionalResponse<List<PromptReply>> known = store.findById(reply.id());
        if (known.wasError()) {
            return false;
        }
        // A known id is a silent no-op so retries never double-count. The
        // check-then-append is not atomic: HttpServer's default
        // single-thread executor keeps retries sequential, but even a
        // racing duplicate cannot double-count, because Aether create
        // rejects an existing preferred id with a Conflict, so the losing
        // append fails (500) rather than persisting twice.
        if (!known.response().isEmpty()) {
            return true;
        }
        return !store.append(reply).wasError();
    }

    private static void send(final HttpExchange exchange, final int status) throws IOException {
        exchange.sendResponseHeaders(status, -1);
        exchange.close();
    }

    // Wire shape of one posted reply; string fields so a bad value fails
    // parsing instead of binding half-converted.
    record ReplyWire(String id, String kind, Integer durationMinutes, String timestamp, String zone) {
    }
}
