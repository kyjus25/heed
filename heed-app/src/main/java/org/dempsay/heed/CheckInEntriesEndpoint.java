package org.dempsay.heed;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;

import com.fasterxml.jackson.annotation.JsonInclude;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;

import org.dempsay.heed.api.CheckInEntry;
import org.dempsay.heed.api.PresenceEvent;
import org.dempsay.heed.api.PresenceWindow;
import org.dempsay.heed.api.SubTaskSplit;
import org.dempsay.heed.core.port.CheckInEntryStore;
import org.dempsay.heed.core.port.PresenceEventStore;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;
import org.dempsay.utils.exceptional.api.ExceptionalSupplier;

/**
 * Handles {@code POST /entries}: a check-in record posted by the agent,
 * and {@code GET /entries}: authenticated recent check-ins for the UI.
 *
 * <p>The presence window is never taken from the wire (PRD 5.3,
 * 2026-12-08): the service derives it from the presence events it has
 * stored (FR-3), and an agent-reported window bound or an elapsed field
 * is an unknown wire field that fails parsing. A plain entry's window
 * spans the stored events after the latest window end any stored entry
 * covers, up to the entry's own timestamp; with no such events the
 * entry is rejected with 400, so the agent flushes events before
 * checking in. A posted {@code correctsId} appends a correction
 * referencing the original entry (FR-6) and reuses the original's
 * already-derived window; an unknown correction target is rejected. Ids
 * the store has already seen are dropped silently, so offline retries
 * never double-count (FR-12).
 *
 * <p>Notes are parsed by Ollama with a short timeout; a down, slow, or
 * degraded model never drops the entry: the raw text is stored with
 * {@code parsed} false for the re-parse sweep (FR-4, FR-5). Missing or
 * null notes are treated as an empty string (HTTP contract), so an
 * entry with nothing to say is stored like any other.
 *
 * <p>Agent and Studio clocks are independent, so the endpoint applies a
 * clock-skew guard (PRD 5.3): an entry whose timestamp is later than
 * {@code studioNow + maxClockSkew} means the agent clock has run ahead,
 * and the entry is rejected with 400 rather than silently accepted or
 * clamped. Events are skew-guarded when appended, so the derivation
 * never sees a future-dated event.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public final class CheckInEntriesEndpoint implements HttpHandler {

    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final CheckInEntryStore store;
    private final PresenceEventStore events;
    private final Clock clock;
    private final Duration maxClockSkew;
    private final OllamaClient ollama;
    private final ZoneId displayZone;

    /**
     * Creates an endpoint using UTC as the display zone.
     *
     * @param store check-in entry store
     * @param events presence event store
     * @param clock service clock
     * @param maxClockSkew tolerated clock skew
     * @param ollama notes parser
     * @since 1.0.0
     */
    public CheckInEntriesEndpoint(final CheckInEntryStore store,
            final PresenceEventStore events, final Clock clock,
            final Duration maxClockSkew, final OllamaClient ollama) {
        this(store, events, clock, maxClockSkew, ollama, ZoneId.of("UTC"));
    }

    /**
     * Creates an endpoint persisting through the given store ports.
     *
     * @param store check-in entry store to append through
     * @param events presence event store the window is derived from
     * @param clock clock supplying the current instant for the skew guard
     * @param maxClockSkew tolerated deviation between agent and Studio clocks
     * @param ollama client parsing the notes into structured records
     * @param displayZone zone used to resolve day queries
     * @since 1.0.0
     */
    public CheckInEntriesEndpoint(final CheckInEntryStore store,
            final PresenceEventStore events,
            final Clock clock, final Duration maxClockSkew, final OllamaClient ollama,
            final ZoneId displayZone) {
        this.store = Objects.requireNonNull(store, "store");
        this.events = Objects.requireNonNull(events, "events");
        this.clock = Objects.requireNonNull(clock, "clock");
        this.maxClockSkew = Objects.requireNonNull(maxClockSkew, "maxClockSkew");
        this.ollama = Objects.requireNonNull(ollama, "ollama");
        this.displayZone = Objects.requireNonNull(displayZone, "displayZone");
    }

    @Override
    public void handle(final HttpExchange exchange) throws IOException {
        if ("GET".equals(exchange.getRequestMethod())
                && Objects.nonNull(query(exchange, "day"))) {
            handleGet(exchange);
            return;
        }
        if (!"POST".equals(exchange.getRequestMethod())) {
            exchange.getResponseHeaders().set("Allow", "POST");
            send(exchange, 405);
            return;
        }
        final String body = new String(
                exchange.getRequestBody().readAllBytes(), StandardCharsets.UTF_8);
        final ExceptionalResponse<ValidatedEntry> validated = validateEntry(body);
        if (validated.wasError()) {
            send(exchange, 400);
            return;
        }
        if (isSkewed(validated.response())) {
            send(exchange, 400);
            return;
        }
        final ExceptionalResponse<List<CheckInEntry>> known =
                store.findById(validated.response().id());
        if (known.wasError()) {
            send(exchange, 500);
            return;
        }
        // A known id is a silent no-op so retries never double-count. The
        // check-then-append is not atomic: HttpServer's default
        // single-thread executor keeps retries sequential, but even a
        // racing duplicate cannot double-count, because Aether create
        // rejects an existing preferred id with a Conflict, so the losing
        // append fails (500) rather than persisting twice.
        if (!known.response().isEmpty()) {
            send(exchange, 200);
            return;
        }
        // The authoritative window is derived from stored events after
        // the entry is known to be new and before the Ollama call, so a
        // down or slow model cannot change the derivation outcome.
        final PresenceWindow window;
        if (Objects.nonNull(validated.response().correctsId())) {
            // A correction re-covers the original's already-derived
            // window; an unknown correction target cannot be derived.
            final ExceptionalResponse<List<CheckInEntry>> original =
                    store.findById(validated.response().correctsId());
            if (original.wasError()) {
                send(exchange, 500);
                return;
            }
            if (original.response().isEmpty()) {
                send(exchange, 400);
                return;
            }
            final CheckInEntry target = original.response().get(0);
            window = new PresenceWindow(target.windowStart(), target.windowEnd());
        } else {
            final ExceptionalResponse<List<PresenceEvent>> stored = events.findAll();
            if (stored.wasError()) {
                send(exchange, 500);
                return;
            }
            final ExceptionalResponse<List<CheckInEntry>> entries = store.findAll();
            if (entries.wasError()) {
                send(exchange, 500);
                return;
            }
            // The window spans the events after the latest window end
            // any stored entry covers, up to the entry's own timestamp.
            final Instant since = entries.response().stream()
                    .map(CheckInEntry::windowEnd)
                    .max(Instant::compareTo)
                    .orElse(Instant.MIN);
            final List<PresenceEvent> covering = stored.response().stream()
                    .filter(event -> event.timestamp().isAfter(since)
                            && !event.timestamp().isAfter(validated.response().timestamp()))
                    .toList();
            if (covering.isEmpty()) {
                // Nothing observed covers the span: the agent flushes
                // events before checking in rather than the service
                // anchoring to bounds it cannot trust.
                send(exchange, 400);
                return;
            }
            // No event-level skew check is needed: events are
            // skew-guarded when appended and the covering filter keeps
            // them at or before the entry timestamp, which the guard
            // above already held within tolerance.
            window = PresenceWindow.derive(covering, clock.instant(), maxClockSkew);
        }
        // Parsing runs only after the entry is known to be new; a down,
        // slow, or degraded model stores the raw text with parsed false
        // rather than dropping the entry (FR-4, FR-5).
        final boolean parsed = ollama.parseReply(validated.response().notes()).wasNoError();
        if (store.append(toEntry(validated.response(), window, parsed)).wasError()) {
            send(exchange, 500);
            return;
        }
        send(exchange, 200);
    }

    private void handleGet(final HttpExchange exchange) throws IOException {
        final String requestedDay = query(exchange, "day");
        final LocalDate day = Objects.isNull(requestedDay) || "today".equals(requestedDay)
                ? LocalDate.now(clock.withZone(displayZone))
                : ExceptionalSupplier.of(() -> LocalDate.parse(requestedDay)).execute().response();
        if (Objects.isNull(day)) {
            send(exchange, 400);
            return;
        }
        final ExceptionalResponse<List<CheckInEntry>> found = store.findAll();
        if (found.wasError()) {
            send(exchange, 500);
            return;
        }
        final List<EntryView> result = found.response().stream()
                .filter(entry -> LocalDate.ofInstant(entry.timestamp(), displayZone).equals(day))
                .sorted((left, right) -> right.timestamp().compareTo(left.timestamp()))
                .map(EntryView::from)
                .toList();
        final ExceptionalResponse<byte[]> body = ExceptionalSupplier.of(
                () -> MAPPER.writeValueAsBytes(result)).execute();
        if (body.wasError()) {
            send(exchange, 500);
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

    private static ExceptionalResponse<ValidatedEntry> validateEntry(final String body) {
        return ExceptionalSupplier.of(() -> {
            final EntryWire wire = MAPPER.readValue(body, EntryWire.class);
            final List<SubTaskSplit> splits = Objects.isNull(wire.splits())
                    ? List.of()
                    : wire.splits().stream()
                            .map(split -> new SubTaskSplit(
                                    split.subTaskId(), Duration.ofMinutes(split.minutes())))
                            .toList();
            // Missing or null notes are treated as an empty string per
            // the HTTP contract, mirroring the optional splits above.
            final String notes = Objects.isNull(wire.notes()) ? "" : wire.notes();
            return new ValidatedEntry(wire.id(), Instant.parse(wire.timestamp()),
                    ZoneId.of(wire.zone()), notes, splits, wire.correctsId());
        }).execute();
    }

    /**
     * Returns whether the entry's timestamp is later than the Studio
     * clock plus the tolerated skew, meaning the agent clock has run
     * ahead (PRD 5.3).
     *
     * @param entry validated entry to check
     * @return true when the entry is future-dated beyond the tolerance
     * @since 1.0.0
     */
    private boolean isSkewed(final ValidatedEntry entry) {
        return entry.timestamp().isAfter(clock.instant().plus(maxClockSkew));
    }

    private static CheckInEntry toEntry(final ValidatedEntry validated,
            final PresenceWindow window, final boolean parsed) {
        return new CheckInEntry(
                validated.id(),
                validated.timestamp(),
                validated.zone(),
                validated.notes(),
                window.start(),
                window.end(),
                validated.splits(),
                validated.correctsId(),
                parsed);
    }

    private static void send(final HttpExchange exchange, final int status, final byte[] body)
            throws IOException {
        exchange.getResponseHeaders().set("Content-Type", "application/json");
        exchange.sendResponseHeaders(status, body.length);
        exchange.getResponseBody().write(body);
        exchange.close();
    }

    private static void send(final HttpExchange exchange, final int status) throws IOException {
        exchange.sendResponseHeaders(status, -1);
        exchange.close();
    }

    // Wire shape of one posted entry; string fields so a bad value fails
    // parsing instead of binding half-converted. An elapsed field and a
    // window bound are unknown here and fail parsing by design: the
    // window derives from stored events, never the wire (FR-3, PRD 5.3).
    record EntryWire(String id, String timestamp, String zone, String notes,
            List<SplitWire> splits, String correctsId) {
    }

    record SplitWire(String subTaskId, Long minutes) {
    }

    // Wire fields validated and converted, before the Ollama parse
    // decides the parsed flag.
    private record ValidatedEntry(
            String id,
            Instant timestamp,
            ZoneId zone,
            String notes,
            List<SubTaskSplit> splits,
            String correctsId) {

        private ValidatedEntry {
            Objects.requireNonNull(id, "id");
            Objects.requireNonNull(timestamp, "timestamp");
            Objects.requireNonNull(zone, "zone");
            Objects.requireNonNull(notes, "notes");
            Objects.requireNonNull(splits, "splits");
        }
    }

    // Wire shape of one returned entry; ISO-8601 strings and long
    // minutes so a plain ObjectMapper serializes without JavaTimeModule.
    @JsonInclude(JsonInclude.Include.NON_NULL)
    record EntryView(
            String id,
            String timestamp,
            String notes,
            String windowStart,
            String windowEnd,
            String zone,
            List<SplitView> splits,
            String correctsId,
            boolean parsed) {

        static EntryView from(final CheckInEntry entry) {
            final List<SplitView> splits = entry.splits().stream()
                    .map(split -> new SplitView(split.subTaskId(), split.minutes().toMinutes()))
                    .toList();
            return new EntryView(
                    entry.id(),
                    entry.timestamp().toString(),
                    entry.notes(),
                    entry.windowStart().toString(),
                    entry.windowEnd().toString(),
                    entry.zone().getId(),
                    splits,
                    entry.correctsId(),
                    entry.parsed());
        }
    }

    record SplitView(String subTaskId, long minutes) {
    }
}
