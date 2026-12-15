package org.dempsay.heed.store;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.util.List;
import java.util.Set;
import java.nio.file.Path;

import org.junit.Before;
import org.junit.Test;
import org.junit.Rule;
import org.junit.rules.TemporaryFolder;

import org.dempsay.aether.store.fs.FileSystemAetherResourceStore;

import org.dempsay.aether.api.access.AetherPrincipal;
import org.dempsay.aether.api.failure.AetherFailure;
import org.dempsay.aether.api.failure.AetherResponses;
import org.dempsay.aether.api.store.AetherPersisted;
import org.dempsay.aether.api.store.AetherResourceStore;
import org.dempsay.aether.store.memory.InMemoryAetherResourceStore;
import org.dempsay.heed.api.CheckInEntry;
import org.dempsay.heed.api.MappingRecord;
import org.dempsay.heed.api.PresenceEvent;
import org.dempsay.heed.api.PresenceEventType;
import org.dempsay.heed.api.PromptReply;
import org.dempsay.heed.api.ReplyKind;
import org.dempsay.heed.api.SubTaskSplit;
import org.dempsay.utils.exceptional.api.ExceptionalListener;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;

/**
 * Tests the committed domain models and append-only store ports,
 * exercised against the real Aether in-memory store (FR-6, FR-10,
 * FR-14).
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public class HeedStoreTest {

    private static final Instant T0 = Instant.parse("2026-12-07T10:00:00Z");
    private static final ZoneId ZONE = ZoneId.of("America/New_York");

    @Rule
    public TemporaryFolder temporary = new TemporaryFolder();

    private AetherPresenceEventStore presenceEvents;
    private AetherCheckInEntryStore entries;
    private AetherMappingRecordStore mappings;
    private AetherPromptReplyStore replies;

    /**
     * Builds the port adapters over fresh in-memory Aether stores.
     *
     * @since 1.0.0
     */
    @Before
    public void setUp() {
        final AetherResourceStore<PresenceEvent> eventStore = new InMemoryAetherResourceStore<>();
        final AetherResourceStore<CheckInEntry> entryStore = new InMemoryAetherResourceStore<>();
        final AetherResourceStore<MappingRecord> recordStore = new InMemoryAetherResourceStore<>();
        final AetherResourceStore<PromptReply> replyStore = new InMemoryAetherResourceStore<>();
        presenceEvents = new AetherPresenceEventStore(eventStore);
        entries = new AetherCheckInEntryStore(entryStore);
        mappings = new AetherMappingRecordStore(recordStore);
        replies = new AetherPromptReplyStore(replyStore);
    }

    /**
     * Appends presence events and reads them back through the port.
     *
     * @since 1.0.0
     */
    @Test
    public void presenceEventsRoundTripThroughPorts() {
        final PresenceEvent first = new PresenceEvent("evt-1", PresenceEventType.ACTIVE, T0, ZONE);
        final PresenceEvent second = new PresenceEvent(
                "evt-2", PresenceEventType.IDLE, T0.plusSeconds(900), ZONE);

        final ExceptionalResponse<PresenceEvent> appended = presenceEvents.append(first);
        assertTrue(appended.wasNoError());
        assertEquals(first, appended.response());

        assertTrue(presenceEvents.append(second).wasNoError());

        final ExceptionalResponse<List<PresenceEvent>> all = presenceEvents.findAll();
        assertTrue(all.wasNoError());
        assertEquals(Set.of(first, second), Set.copyOf(all.response()));
    }

    /**
     * Retires a presence event through the port: the retired event
     * comes back, it is gone from the store afterwards, and retiring an
     * unknown id is a failure (FR-15 archiving).
     *
     * @since 1.0.0
     */
    @Test
    public void presenceEventRetireRemovesEventAndRejectsUnknownId() {
        final PresenceEvent event = new PresenceEvent(
                "evt-1", PresenceEventType.ACTIVE, T0, ZONE);
        assertTrue(presenceEvents.append(event).wasNoError());

        final ExceptionalResponse<PresenceEvent> retired = presenceEvents.retire("evt-1");
        assertTrue(retired.wasNoError());
        assertEquals(event, retired.response());

        assertTrue(presenceEvents.findById("evt-1").response().isEmpty());
        assertTrue(presenceEvents.retire("evt-1").wasError());
    }

    /**
     * Appends check-in entries and reads them back through the port,
     * including an empty result for a missing id.
     *
     * @since 1.0.0
     */
    @Test
    public void checkInEntriesAppendFindAllAndFindById() {
        final CheckInEntry entry = new CheckInEntry(
                "entry-1", T0, ZONE, "morning focus",
                T0.minusSeconds(3600), T0,
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(45))),
                null, true);

        final ExceptionalResponse<CheckInEntry> appended = entries.append(entry);
        assertTrue(appended.wasNoError());
        assertEquals(entry, appended.response());

        final ExceptionalResponse<List<CheckInEntry>> all = entries.findAll();
        assertTrue(all.wasNoError());
        assertEquals(List.of(entry), all.response());

        final ExceptionalResponse<List<CheckInEntry>> byId = entries.findById("entry-1");
        assertTrue(byId.wasNoError());
        assertEquals(List.of(entry), byId.response());

        final ExceptionalResponse<List<CheckInEntry>> missing = entries.findById("no-such-id");
        assertTrue(missing.wasNoError());
        assertTrue(missing.response().isEmpty());
    }

    /**
     * Appends mapping records and reads them back through the port,
     * including an empty result for an unmatched entry id.
     *
     * @since 1.0.0
     */
    @Test
    public void mappingRecordsAppendFindAllAndFindByEntryId() {
        final MappingRecord first = new MappingRecord("map-1", "entry-1", "st-1", "Focus work", T0);
        final MappingRecord second = new MappingRecord(
                "map-2", "entry-1", "st-2", "Reviews", T0.plusSeconds(60));
        final MappingRecord other = new MappingRecord(
                "map-3", "entry-2", "st-1", "Focus work", T0.plusSeconds(120));

        assertTrue(mappings.append(first).wasNoError());
        assertTrue(mappings.append(second).wasNoError());
        assertTrue(mappings.append(other).wasNoError());

        final ExceptionalResponse<List<MappingRecord>> all = mappings.findAll();
        assertTrue(all.wasNoError());
        assertEquals(Set.of(first, second, other), Set.copyOf(all.response()));

        final ExceptionalResponse<List<MappingRecord>> byEntry = mappings.findByEntryId("entry-1");
        assertTrue(byEntry.wasNoError());
        assertEquals(List.of(first, second), byEntry.response());

        final ExceptionalResponse<List<MappingRecord>> missing = mappings.findByEntryId("no-such-entry");
        assertTrue(missing.wasNoError());
        assertTrue(missing.response().isEmpty());
    }

    /**
     * Appends prompt replies and reads them back through the port,
     * including an empty result for a missing id (FR-2).
     *
     * @since 1.0.0
     */
    @Test
    public void promptRepliesAppendFindAllAndFindById() {
        final PromptReply snooze = new PromptReply(
                "reply-1", ReplyKind.SNOOZE_15, null, T0, ZONE);
        final PromptReply meeting = new PromptReply(
                "reply-2", ReplyKind.IN_A_MEETING, 45, T0.plusSeconds(60), ZONE);

        final ExceptionalResponse<PromptReply> appended = replies.append(snooze);
        assertTrue(appended.wasNoError());
        assertEquals(snooze, appended.response());

        assertTrue(replies.append(meeting).wasNoError());

        final ExceptionalResponse<List<PromptReply>> all = replies.findAll();
        assertTrue(all.wasNoError());
        assertEquals(Set.of(snooze, meeting), Set.copyOf(all.response()));

        final ExceptionalResponse<List<PromptReply>> byId = replies.findById("reply-1");
        assertTrue(byId.wasNoError());
        assertEquals(List.of(snooze), byId.response());

        final ExceptionalResponse<List<PromptReply>> missing = replies.findById("no-such-id");
        assertTrue(missing.wasNoError());
        assertTrue(missing.response().isEmpty());
    }

    /**
     * Filesystem stores retain resources and unique-id constraints after a
     * new store instance opens the same directory, proving the production
     * launcher does not silently use an in-memory store.
     *
     * @throws Exception when the temporary directory cannot be created
     * @since 1.1.0
     */
    @Test
    public void filesystemStoresSurviveRestartAndDeduplicate() throws Exception {
        final Path root = temporary.newFolder().toPath();
        final Path eventsRoot = root.resolve("events");
        final Path entriesRoot = root.resolve("entries");
        final Path mappingsRoot = root.resolve("mappings");
        final PresenceEvent event = new PresenceEvent(
                "evt-fs", PresenceEventType.ACTIVE, T0, ZONE);
        final CheckInEntry entry = new CheckInEntry(
                "entry-fs", T0, ZONE, "persisted", T0.minusSeconds(60), T0,
                List.of(), null, true);
        final MappingRecord mapping = new MappingRecord(
                "map-fs", "entry-fs", "st-fs", "Persisted", T0);
        final AetherPresenceEventStore firstEvents = new AetherPresenceEventStore(
                new FileSystemAetherResourceStore<>(eventsRoot, PresenceEvent.class));
        final AetherCheckInEntryStore firstEntries = new AetherCheckInEntryStore(
                new FileSystemAetherResourceStore<>(entriesRoot, CheckInEntry.class));
        final AetherMappingRecordStore firstMappings = new AetherMappingRecordStore(
                new FileSystemAetherResourceStore<>(mappingsRoot, MappingRecord.class));
        assertTrue(firstEvents.append(event).wasNoError());
        assertTrue(firstEntries.append(entry).wasNoError());
        assertTrue(firstMappings.append(mapping).wasNoError());

        final AetherPresenceEventStore reopenedEvents = new AetherPresenceEventStore(
                new FileSystemAetherResourceStore<>(eventsRoot, PresenceEvent.class));
        final AetherCheckInEntryStore reopenedEntries = new AetherCheckInEntryStore(
                new FileSystemAetherResourceStore<>(entriesRoot, CheckInEntry.class));
        final AetherMappingRecordStore reopenedMappings = new AetherMappingRecordStore(
                new FileSystemAetherResourceStore<>(mappingsRoot, MappingRecord.class));
        assertEquals(List.of(event), reopenedEvents.findById(event.id()).response());
        assertEquals(List.of(entry), reopenedEntries.findById(entry.id()).response());
        assertEquals(List.of(mapping), reopenedMappings.findByEntryId(entry.id()).response());
        assertTrue(reopenedEvents.append(event).wasError());
        assertTrue(reopenedEntries.append(entry).wasError());
        assertTrue(reopenedMappings.append(mapping).wasError());
    }

    /**
     * A backing store failure other than a miss propagates as a
     * failure response rather than an empty success.
     *
     * @since 1.0.0
     */
    @Test
    public void findByIdPropagatesBackingStoreFailures() {
        final AetherPresenceEventStore brokenEvents =
                new AetherPresenceEventStore(new FailingReadStore<>());
        assertTrue(brokenEvents.findById("evt-1").wasError());

        final AetherCheckInEntryStore brokenEntries =
                new AetherCheckInEntryStore(new FailingReadStore<>());
        assertTrue(brokenEntries.findById("entry-1").wasError());

        final AetherPromptReplyStore brokenReplies =
                new AetherPromptReplyStore(new FailingReadStore<>());
        assertTrue(brokenReplies.findById("reply-1").wasError());
    }

    /**
     * In-memory store whose reads always fail, standing in for a
     * durable store outage.
     *
     * @param <T> domain resource type
     * @since 1.0.0
     */
    private static final class FailingReadStore<T> extends InMemoryAetherResourceStore<T> {

        @Override
        public ExceptionalResponse<AetherPersisted<T>> read(
                final ExceptionalListener onError,
                final AetherPrincipal principal,
                final String id) {
            return AetherResponses.fail(onError, AetherFailure.Internal, "read failed");
        }
    }
}
