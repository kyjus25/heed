package org.dempsay.heed;

import java.io.IOException;
import java.io.OutputStream;
import java.time.ZoneId;
import java.util.List;
import java.util.Objects;

import com.fasterxml.jackson.annotation.JsonInclude;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;

import org.dempsay.heed.api.WeeklyReport;
import org.dempsay.heed.core.service.WeeklyRollup;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;
import org.dempsay.utils.exceptional.api.ExceptionalSupplier;

/**
 * Handles {@code GET /week}: the current week's rollup as JSON — the
 * planned SP sub-tasks with the time recorded against each, the
 * unplanned time, and the service's configured display zone
 * (TODO item 12, FR-7, issue #24).
 *
 * <p>API-key authentication is inherited from
 * {@link HttpAdapter#createContext(String, HttpHandler)}: requests
 * without a valid {@link ApiKeys#HEADER} key are answered 401 before
 * this handler runs. Store or catalog read failures answer 500.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public final class WeekEndpoint implements HttpHandler {

    private static final ObjectMapper MAPPER = new ObjectMapper();

    private final WeeklyRollup rollup;
    private final ZoneId displayZone;

    /**
     * Creates an endpoint reading through the given rollup and reporting
     * the service's configured display zone in each response.
     *
     * @param rollup the weekly rollup service
     * @param displayZone configured service display zone
     * @since 1.1.0
     */
    public WeekEndpoint(final WeeklyRollup rollup, final ZoneId displayZone) {
        this.rollup = Objects.requireNonNull(rollup, "rollup");
        this.displayZone = Objects.requireNonNull(displayZone, "displayZone");
    }

    @Override
    public void handle(final HttpExchange exchange) throws IOException {
        final ExceptionalResponse<WeeklyReport> reported = rollup.rollup();
        if (reported.wasError()) {
            send(exchange, 500);
            return;
        }
        final ExceptionalResponse<byte[]> rendered = render(reported.response());
        if (rendered.wasError()) {
            send(exchange, 500);
            return;
        }
        send(exchange, 200, rendered.response());
    }

    private ExceptionalResponse<byte[]> render(final WeeklyReport report) {
        // Normalize ZoneOffset.UTC ("Z") to "UTC" so clients always receive
        // a valid IANA timeZone identifier (same normalization as TimelineEndpoint).
        final String zoneId = "Z".equals(displayZone.getId()) ? "UTC" : displayZone.getId();
        return ExceptionalSupplier.of(() -> MAPPER.writeValueAsBytes(
                new WeekWire(report.weekStart().toString(),
                        report.weekEnd().toString(), report.subTasks(),
                        report.unplannedMinutes(), zoneId))).execute();
    }

    private static void send(final HttpExchange exchange, final int status) throws IOException {
        exchange.sendResponseHeaders(status, -1);
        exchange.close();
    }

    private static void send(final HttpExchange exchange, final int status, final byte[] body)
            throws IOException {
        exchange.getResponseHeaders().set("Content-Type", "application/json");
        exchange.sendResponseHeaders(status, body.length);
        final OutputStream out = exchange.getResponseBody();
        out.write(body);
        out.close();
        exchange.close();
    }

    // Wire shape of the week response; component order is the JSON
    // field order.
    @JsonInclude(JsonInclude.Include.NON_NULL)
    record WeekWire(String weekStart, String weekEnd,
            List<WeeklyReport.SubTaskTime> subTasks, long unplannedMinutes,
            String displayZone) {
    }
}
