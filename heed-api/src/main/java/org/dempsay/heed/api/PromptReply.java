package org.dempsay.heed.api;

import java.time.Instant;
import java.time.ZoneId;
import java.util.Objects;

/**
 * A one-tap reply posted by the agent in place of a free-text check-in
 * (FR-2).
 *
 * <p>Replies are stored first and honored by the scheduler: a
 * {@link ReplyKind#SNOOZE_15} reply suppresses all prompts for 15 minutes,
 * and an {@link ReplyKind#IN_A_MEETING} reply holds scheduled check-in
 * prompts until the next check-in entry is posted.
 *
 * @param id unique reply id
 * @param kind one-tap reply kind
 * @param durationMinutes meeting duration in minutes, or {@code null} for snooze
 * @param timestamp UTC instant the reply was sent
 * @param zone zone in which the reply was sent
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public record PromptReply(
        String id,
        ReplyKind kind,
        Integer durationMinutes,
        Instant timestamp,
        ZoneId zone) {

    public PromptReply {
        Objects.requireNonNull(id, "id");
        Objects.requireNonNull(kind, "kind");
        Objects.requireNonNull(timestamp, "timestamp");
        Objects.requireNonNull(zone, "zone");
        if (kind == ReplyKind.IN_A_MEETING
                && (Objects.isNull(durationMinutes) || durationMinutes < 15
                        || durationMinutes > 120 || durationMinutes % 15 != 0)) {
            throw new IllegalArgumentException("meeting duration must be 15-minute increments from 15 to 120");
        }
        if (kind == ReplyKind.SNOOZE_15 && Objects.nonNull(durationMinutes)) {
            throw new IllegalArgumentException("snooze must not have a duration");
        }
    }
}
