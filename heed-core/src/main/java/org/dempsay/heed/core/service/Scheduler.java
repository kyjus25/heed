package org.dempsay.heed.core.service;

import java.time.Duration;
import java.time.Instant;
import java.time.LocalTime;
import java.time.ZonedDateTime;
import java.util.Comparator;
import java.util.List;
import java.util.Objects;
import java.util.Optional;

import org.dempsay.heed.api.CheckInEntry;
import org.dempsay.heed.api.Decision;
import org.dempsay.heed.api.PresenceEvent;
import org.dempsay.heed.api.PresenceEventType;
import org.dempsay.heed.api.PresenceWindow;
import org.dempsay.heed.api.PromptPolicy;
import org.dempsay.heed.api.PromptReply;
import org.dempsay.heed.api.ReplyKind;
import org.dempsay.heed.api.WorkingHours;

/**
 * Prompt scheduler (PRD 5.2, FR-1, FR-2, FR-8, FR-9): decides the
 * prompt policy from observed presence events, check-in entries, and
 * one-tap replies.
 *
 * <p>Pure computation: the caller supplies the current instant, the
 * observed events, the recorded entries, and the posted replies; the
 * service owns all working-hours math. Policies evaluate in this order:
 *
 * <ol>
 *   <li>No observed events, or the machine is currently idle or locked:
 *   {@code quiet}. A locked machine cannot be prompted, and an idle
 *   event already means idle beyond the configured threshold (FR-1),
 *   which suppresses prompts.</li>
 *   <li>Snooze: a {@code snooze-15} reply at or before the current
 *   instant suppresses all prompts — including away-recovery — for 15
 *   minutes (FR-2).</li>
 *   <li>Return from away: an {@code active} or {@code woke} event
 *   following a {@code locked} gap of more than {@link #AWAY_THRESHOLD},
 *   not yet covered by a check-in entry, yields {@code away-recovery}
 *   with the away window (FR-2). This is an active-machine prompt, so it
 *   applies at any hour, including weekends and outside working hours
 *   (FR-9).</li>
 *   <li>In a meeting: an {@code in-a-meeting} reply at or before the
 *   current instant holds scheduled check-in prompts until a check-in
 *   entry is posted at or after the reply (FR-2). Away-recovery is not
 *   held — it is the highest-value prompt.</li>
 *   <li>Outside the configured working-hours window — weekends skipped:
 *   {@code quiet}. The service never prompts on a schedule outside
 *   working hours (FR-8, FR-9). The window start is inclusive and the
 *   end is exclusive.</li>
 *   <li>Cadence: {@link #CADENCE} of active presence since the last
 *   check-in — counted on the observed-event timeline, not wall clock,
 *   with intervals clipped to the window — yields {@code ask};
 *   otherwise {@code quiet}. Before the first check-in, cadence counts
 *   from the first observed event.</li>
 * </ol>
 *
 * <p>A due {@code ask} or {@code away-recovery} prompt is held while the
 * machine is still being typed on: if the latest observed event is within
 * {@link #inputLull} of the current instant, the policy is {@code quiet}
 * so the prompt does not land mid-sentence (FR-2).
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public final class Scheduler {

    /** Active presence that makes a check-in due. */
    public static final Duration CADENCE = Duration.ofMinutes(45);

    /** Away gap beyond which a return triggers the recovery question. */
    public static final Duration AWAY_THRESHOLD = Duration.ofMinutes(30);

    /** Prompts suppressed for this long after a snooze-15 reply (FR-2). */
    public static final Duration SNOOZE = Duration.ofMinutes(15);

    private final WorkingHours workingHours;
    private final Duration inputLull;

    /**
     * Creates a scheduler for the given working-hours window and input
     * lull.
     *
     * @param workingHours window gating scheduled prompts
     * @param inputLull quiet time without typing after which a due prompt
     *     is released; must not be negative
     * @since 1.0.0
     */
    public Scheduler(final WorkingHours workingHours, final Duration inputLull) {
        this.workingHours = Objects.requireNonNull(workingHours, "workingHours");
        Objects.requireNonNull(inputLull, "inputLull");
        if (inputLull.isNegative()) {
            throw new IllegalArgumentException("inputLull must not be negative");
        }
        this.inputLull = inputLull;
    }

    /**
     * Decides the prompt policy at the given instant, ignoring one-tap
     * replies.
     *
     * @param studioNow current instant on the Studio clock
     * @param events observed presence events; may be empty
     * @param entries recorded check-in entries; may be empty
     * @return the prompt policy for this instant
     * @since 1.0.0
     */
    public PromptPolicy policy(final Instant studioNow,
            final List<PresenceEvent> events,
            final List<CheckInEntry> entries) {
        return decision(studioNow, events, entries, List.of()).policy();
    }

    /**
     * Decides the full prompt decision at the given instant.
     *
     * @param studioNow current instant on the Studio clock
     * @param events observed presence events; may be empty
     * @param entries recorded check-in entries; may be empty
     * @param replies one-tap replies posted by the agent; may be empty
     * @return the decision for this instant, carrying the away window
     *     when the policy is away-recovery
     * @since 1.0.0
     */
    public Decision decision(final Instant studioNow,
            final List<PresenceEvent> events,
            final List<CheckInEntry> entries,
            final List<PromptReply> replies) {
        Objects.requireNonNull(studioNow, "studioNow");
        Objects.requireNonNull(events, "events");
        Objects.requireNonNull(entries, "entries");
        Objects.requireNonNull(replies, "replies");
        if (events.isEmpty()) {
            return quiet();
        }
        final List<PresenceEvent> ordered = events.stream()
                .sorted(Comparator.comparing(PresenceEvent::timestamp))
                .toList();
        final PresenceEvent latest = ordered.get(ordered.size() - 1);
        if (latest.type() == PresenceEventType.IDLE
                || latest.type() == PresenceEventType.LOCKED) {
            return quiet();
        }
        if (snoozed(studioNow, replies)) {
            return quiet();
        }
        final Optional<PresenceWindow> away = awayWindow(ordered, entries);
        if (away.isPresent()) {
            return lullHeld(latest, studioNow)
                    ? quiet()
                    : new Decision(PromptPolicy.AWAY_RECOVERY, away.get());
        }
        if (inMeeting(entries, replies, studioNow)) {
            return quiet();
        }
        if (!withinWorkingHours(studioNow)) {
            return quiet();
        }
        final Instant since = lastCheckIn(entries)
                .orElseGet(() -> ordered.get(0).timestamp());
        final Duration active = activePresence(ordered, since, studioNow);
        if (active.compareTo(CADENCE) < 0) {
            return quiet();
        }
        return lullHeld(latest, studioNow) ? quiet() : new Decision(PromptPolicy.ASK, null);
    }

    private static Decision quiet() {
        return new Decision(PromptPolicy.QUIET, null);
    }

    private static Optional<Instant> lastCheckIn(final List<CheckInEntry> entries) {
        return entries.stream()
                .map(CheckInEntry::timestamp)
                .max(Instant::compareTo);
    }

    private static Optional<PresenceWindow> awayWindow(final List<PresenceEvent> ordered,
            final List<CheckInEntry> entries) {
        PresenceEvent lastLocked = null;
        for (final PresenceEvent event : ordered) {
            if (event.type() == PresenceEventType.LOCKED) {
                lastLocked = event;
            }
        }
        if (Objects.isNull(lastLocked)) {
            return Optional.empty();
        }
        PresenceEvent returned = null;
        for (final PresenceEvent event : ordered) {
            if (event.timestamp().isAfter(lastLocked.timestamp())
                    && (event.type() == PresenceEventType.ACTIVE
                            || event.type() == PresenceEventType.WOKE)) {
                returned = event;
                break;
            }
        }
        if (Objects.isNull(returned) || Duration.between(lastLocked.timestamp(),
                returned.timestamp()).compareTo(AWAY_THRESHOLD) <= 0) {
            return Optional.empty();
        }
        // A check-in at or after the return covers the away window.
        final Instant returnAt = returned.timestamp();
        final boolean covered = entries.stream()
                .anyMatch(entry -> !entry.timestamp().isBefore(returnAt));
        return covered
                ? Optional.empty()
                : Optional.of(new PresenceWindow(lastLocked.timestamp(), returnAt));
    }

    private static boolean snoozed(final Instant studioNow, final List<PromptReply> replies) {
        return replies.stream()
                .filter(reply -> reply.kind() == ReplyKind.SNOOZE_15)
                .filter(reply -> !reply.timestamp().isAfter(studioNow))
                .anyMatch(reply -> studioNow.isBefore(reply.timestamp().plus(SNOOZE)));
    }

    private static boolean inMeeting(final List<CheckInEntry> entries,
            final List<PromptReply> replies, final Instant studioNow) {
        return replies.stream()
                .filter(reply -> reply.kind() == ReplyKind.IN_A_MEETING)
                .filter(reply -> !reply.timestamp().isAfter(studioNow))
                .filter(reply -> studioNow.isBefore(reply.timestamp()
                        .plusSeconds(reply.durationMinutes().longValue() * 60L)))
                .anyMatch(reply -> entries.stream()
                        .noneMatch(entry -> !entry.timestamp().isBefore(reply.timestamp())));
    }

    private boolean lullHeld(final PresenceEvent latest, final Instant studioNow) {
        return Duration.between(latest.timestamp(), studioNow).compareTo(inputLull) < 0;
    }

    private boolean withinWorkingHours(final Instant studioNow) {
        final ZonedDateTime local = studioNow.atZone(workingHours.zone());
        if (!workingHours.days().contains(local.getDayOfWeek())) {
            return false;
        }
        final LocalTime time = local.toLocalTime();
        return !time.isBefore(workingHours.start()) && time.isBefore(workingHours.end());
    }

    private static Duration activePresence(final List<PresenceEvent> ordered,
            final Instant since, final Instant until) {
        Duration active = Duration.ZERO;
        Instant activeStart = null;
        for (final PresenceEvent event : ordered) {
            if (event.type() == PresenceEventType.ACTIVE) {
                if (Objects.isNull(activeStart)) {
                    activeStart = event.timestamp();
                }
            } else if (event.type() != PresenceEventType.WOKE && Objects.nonNull(activeStart)) {
                active = active.plus(activeSlice(activeStart, event.timestamp(), since, until));
                activeStart = null;
            }
        }
        if (Objects.nonNull(activeStart)) {
            active = active.plus(activeSlice(activeStart, until, since, until));
        }
        return active;
    }

    private static Duration activeSlice(final Instant start, final Instant end,
            final Instant since, final Instant until) {
        final Instant from = start.isBefore(since) ? since : start;
        final Instant to = end.isAfter(until) ? until : end;
        return to.isAfter(from) ? Duration.between(from, to) : Duration.ZERO;
    }
}
