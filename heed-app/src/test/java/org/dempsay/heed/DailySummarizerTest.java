package org.dempsay.heed;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.Comparator;
import java.util.List;

import org.junit.Before;
import org.junit.Rule;
import org.junit.Test;
import org.junit.rules.TemporaryFolder;

import org.dempsay.aether.api.access.AetherPrincipal;
import org.dempsay.aether.api.store.AetherAck;
import org.dempsay.aether.api.store.AetherPersisted;
import org.dempsay.aether.api.store.AetherResourceStore;
import org.dempsay.aether.api.store.UpdateOptions;
import org.dempsay.heed.api.CheckInEntry;
import org.dempsay.heed.api.DailySummary;
import org.dempsay.heed.api.MappingRecord;
import org.dempsay.heed.api.SubTask;
import org.dempsay.heed.api.SubTaskSplit;
import org.dempsay.heed.api.UnmatchedPost;
import org.dempsay.heed.api.WorkingHours;
import org.dempsay.heed.core.port.CheckInEntryStore;
import org.dempsay.heed.core.port.DailySummaryStore;
import org.dempsay.heed.core.port.MappingRecordStore;
import org.dempsay.heed.core.port.UnmatchedPostStore;
import org.dempsay.heed.core.service.DailySummarizer;
import org.dempsay.heed.store.AetherMappingRecordStore;
import org.dempsay.heed.store.HeedStoreFactory;
import org.dempsay.heed.store.HeedStoreGraph;
import org.dempsay.utils.exceptional.api.ExceptionalListener;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;

/**
 * Tests for {@link DailySummarizer} against the in-memory Aether
 * stores (TODO item 11, FR-11): the job catches up for missed days,
 * maps the previous day's entries with a snapshotted sub-task id and
 * title, and batches a day's unmatched work into exactly one
 * no-carrier post.
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public class DailySummarizerTest {

    private static final ZoneId CHICAGO = ZoneId.of("America/Chicago");

    // Fixed Studio clock: Chicago 2026-12-06 09:00, so every day
    // before 2026-12-06 is owed for summarization.
    private static final Clock CLOCK =
            Clock.fixed(Instant.parse("2026-12-06T15:00:00Z"), ZoneOffset.UTC);

    @Rule
    public TemporaryFolder temporary = new TemporaryFolder();

    private CheckInEntryStore entries;
    private MappingRecordStore mappings;
    private FakeSubTaskCatalog catalog;
    private DailySummaryStore summaries;
    private UnmatchedPostStore posts;
    private DailySummarizer summarizer;

    /**
     * Creates fresh in-memory stores and a job over them.
     *
     * @since 1.0.0
     */
    @Before
    public void setUp() {
        final HeedStoreGraph stores = HeedStoreFactory.create(false, null);
        entries = stores.entries();
        mappings = stores.mappings();
        catalog = new FakeSubTaskCatalog();
        summaries = stores.summaries();
        posts = stores.unmatchedPosts();
        summarizer = new DailySummarizer(entries, mappings, catalog, summaries, posts,
                WorkingHours.defaults(), CLOCK);
    }

    /**
     * With no watermark the job bootstraps from the oldest entry and
     * watermarks every day up to yesterday, including days with no
     * entries; a second run owes nothing and appends nothing twice.
     *
     * @since 1.0.0
     */
    @Test
    public void catchesUpMissedDaysIncludingEmptyDays() {
        assertTrue(entries.append(entry("e1", "2026-12-03T20:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(30))))).wasNoError());
        assertTrue(entries.append(entry("e2", "2026-12-04T19:00:00Z", List.of())).wasNoError());
        // The catalog knows st-1; the job never derives it from
        // mapping history.
        catalog.seed(new SubTask("st-1", "Focus work"));

        final ExceptionalResponse<Integer> ran = summarizer.summarize();
        assertTrue(ran.wasNoError());
        assertEquals(Integer.valueOf(3), ran.response());

        final ExceptionalResponse<List<DailySummary>> watermarks = summaries.findAll();
        assertTrue(watermarks.wasNoError());
        // The store lists by record id, so sort by day to compare.
        assertEquals(List.of(LocalDate.of(2026, 12, 3), LocalDate.of(2026, 12, 4),
                        LocalDate.of(2026, 12, 5)),
                watermarks.response().stream().map(DailySummary::day).sorted().toList());

        // e1 maps to the known sub-task with its snapshotted title;
        // e2 has no splits and lands in the one post for its day.
        final ExceptionalResponse<List<MappingRecord>> mapped = mappings.findAll();
        assertTrue(mapped.wasNoError());
        assertEquals(1, mapped.response().size());
        final MappingRecord e1 = findByEntry(mapped.response(), "e1");
        assertEquals("st-1", e1.subTaskId());
        assertEquals("Focus work", e1.subTaskTitle());

        final ExceptionalResponse<List<UnmatchedPost>> stored = posts.findAll();
        assertTrue(stored.wasNoError());
        assertEquals(1, stored.response().size());
        assertEquals(LocalDate.of(2026, 12, 4), stored.response().get(0).day());
        assertEquals(List.of("e2"), stored.response().get(0).entryIds());

        // The second run owes nothing: the latest watermark is
        // yesterday, and no record is appended twice.
        final ExceptionalResponse<Integer> again = summarizer.summarize();
        assertTrue(again.wasNoError());
        assertEquals(Integer.valueOf(0), again.response());
        assertEquals(1, mappings.findAll().response().size());
        assertEquals(1, posts.findAll().response().size());
        assertEquals(3, summaries.findAll().response().size());
    }

    /**
     * A mapping record snapshots the sub-task id and title at mapping
     * time: a later mapping carrying an updated title never rewrites
     * the earlier records (FR-6, FR-7).
     *
     * @since 1.0.0
     */
    @Test
    public void snapshotsSubTaskIdAndTitleAtMappingTime() {
        assertTrue(mappings.append(new MappingRecord("map-1", "seed-1", "st-1",
                "Focus work", Instant.parse("2026-12-01T15:00:00Z"))).wasNoError());
        assertTrue(entries.append(entry("e1", "2026-12-05T20:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(45))))).wasNoError());
        // The catalog knows st-1, so e1's split maps with its title.
        catalog.seed(new SubTask("st-1", "Focus work"));

        assertTrue(summarizer.summarize().wasNoError());

        // A later mapping carries an updated title for the same
        // sub-task; the snapshotted record must not change.
        assertTrue(mappings.append(new MappingRecord("map-2", "seed-2", "st-1",
                "Deep focus", Instant.parse("2026-12-05T21:00:00Z"))).wasNoError());

        final ExceptionalResponse<List<MappingRecord>> mapped = mappings.findAll();
        assertTrue(mapped.wasNoError());
        assertEquals(3, mapped.response().size());
        final MappingRecord e1 = findByEntry(mapped.response(), "e1");
        assertEquals("st-1", e1.subTaskId());
        assertEquals("Focus work", e1.subTaskTitle());
        assertEquals("Deep focus", findByEntry(mapped.response(), "seed-2").subTaskTitle());

        // All work matched, so the day leaves no post.
        final ExceptionalResponse<List<UnmatchedPost>> stored = posts.findAll();
        assertTrue(stored.wasNoError());
        assertTrue(stored.response().isEmpty());
    }

    /**
     * Unmatched work — entries with no splits, and entries whose splits
     * name a sub-task outside the known catalog — is batched into
     * exactly one no-carrier post per day, while the day's known
     * splits still map.
     *
     * @since 1.0.0
     */
    @Test
    public void batchesUnmatchedWorkIntoOnePostPerDay() {
        // The catalog knows st-1; the job never derives it from
        // mapping history.
        catalog.seed(new SubTask("st-1", "Focus work"));
        assertTrue(entries.append(entry("u1", "2026-12-04T18:00:00Z", List.of())).wasNoError());
        assertTrue(entries.append(entry("u2", "2026-12-04T19:00:00Z", List.of())).wasNoError());
        assertTrue(entries.append(entry("u3", "2026-12-04T20:00:00Z", List.of())).wasNoError());
        // Known split plus an unknown one: the known split maps and the
        // entry still lands in the post.
        assertTrue(entries.append(entry("u4", "2026-12-04T21:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(20)),
                        new SubTaskSplit("st-9", Duration.ofMinutes(10))))).wasNoError());
        assertTrue(entries.append(entry("u5", "2026-12-05T18:00:00Z", List.of())).wasNoError());

        final ExceptionalResponse<Integer> ran = summarizer.summarize();
        assertTrue(ran.wasNoError());
        assertEquals(Integer.valueOf(2), ran.response());

        final ExceptionalResponse<List<UnmatchedPost>> stored = posts.findAll();
        assertTrue(stored.wasNoError());
        assertEquals(2, stored.response().size());
        // The store lists by record id, so sort by day to compare.
        final List<UnmatchedPost> byDay = stored.response().stream()
                .sorted(Comparator.comparing(UnmatchedPost::day))
                .toList();
        assertEquals(LocalDate.of(2026, 12, 4), byDay.get(0).day());
        assertEquals(List.of("u1", "u2", "u3", "u4"), byDay.get(0).entryIds());
        assertEquals(LocalDate.of(2026, 12, 5), byDay.get(1).day());
        assertEquals(List.of("u5"), byDay.get(1).entryIds());

        // The one known split of u4 still mapped.
        final ExceptionalResponse<List<MappingRecord>> mapped = mappings.findAll();
        assertTrue(mapped.wasNoError());
        assertEquals(1, mapped.response().size());
        final MappingRecord u4 = findByEntry(mapped.response(), "u4");
        assertEquals("st-1", u4.subTaskId());
    }

    /**
     * Today is never summarized: it is owed by the next day's run, so
     * an entry from today leaves no new watermark, mapping, or post.
     *
     * @since 1.0.0
     */
    @Test
    public void leavesTodayUnsummarized() {
        assertTrue(entries.append(entry("e1", "2026-12-06T15:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(30))))).wasNoError());

        final ExceptionalResponse<Integer> ran = summarizer.summarize();
        assertTrue(ran.wasNoError());
        assertEquals(Integer.valueOf(0), ran.response());
        assertTrue(summaries.findAll().response().isEmpty());
        // No mapping exists: today's entry was not mapped.
        assertTrue(mappings.findAll().response().isEmpty());
        assertTrue(posts.findAll().response().isEmpty());
    }

    /**
     * With no entries and no watermark there is nothing to bootstrap
     * from: the run is a no-op.
     *
     * @since 1.0.0
     */
    @Test
    public void noEntriesIsANoOp() {
        final ExceptionalResponse<Integer> ran = summarizer.summarize();
        assertTrue(ran.wasNoError());
        assertEquals(Integer.valueOf(0), ran.response());
        assertTrue(summaries.findAll().response().isEmpty());
    }

    /**
     * A failed day stops the pass: when day N's append fails, day N+1
     * is not summarized ahead of it, and the next run retries from the
     * failed day (Peyton review of d3acfbe, blocking fix #2).
     *
     * @since 1.0.0
     */
    @Test
    public void failedDayStopsThePassAndIsRetried() {
        // The catalog knows st-1, so both days' splits attempt an
        // append against the failing store.
        catalog.seed(new SubTask("st-1", "Focus work"));
        assertTrue(entries.append(entry("e1", "2026-12-04T18:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(30))))).wasNoError());
        assertTrue(entries.append(entry("e2", "2026-12-05T18:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(45))))).wasNoError());

        // Fail every mapping append for the first run: day 2026-12-04
        // fails, so the pass must stop and 2026-12-05 must not run.
        final AetherMappingRecordStore failing = new AetherMappingRecordStore(
                new AetherResourceStore<MappingRecord>() {
                    @Override
                    public ExceptionalResponse<AetherPersisted<MappingRecord>> create(
                            final ExceptionalListener listener,
                            final AetherPrincipal principal, final MappingRecord resource) {
                        return ExceptionalResponse.failure();
                    }

                    @Override
                    public ExceptionalResponse<AetherPersisted<MappingRecord>> create(
                            final ExceptionalListener listener,
                            final AetherPrincipal principal, final MappingRecord resource,
                            final String id) {
                        return ExceptionalResponse.failure();
                    }

                    @Override
                    public ExceptionalResponse<AetherPersisted<MappingRecord>> read(
                            final ExceptionalListener listener,
                            final AetherPrincipal principal, final String id) {
                        return ExceptionalResponse.failure();
                    }

                    @Override
                    public ExceptionalResponse<List<AetherPersisted<MappingRecord>>> list(
                            final ExceptionalListener listener,
                            final AetherPrincipal principal) {
                        // The catalog is the fake and knows st-1; the
                        // empty history only means no dedup keys.
                        return ExceptionalResponse.success(List.of());
                    }

                    @Override
                    public ExceptionalResponse<AetherPersisted<MappingRecord>> update(
                            final ExceptionalListener listener,
                            final AetherPrincipal principal, final String id,
                            final MappingRecord resource, final String version,
                            final UpdateOptions options) {
                        return ExceptionalResponse.failure();
                    }

                    @Override
                    public ExceptionalResponse<AetherAck> delete(
                            final ExceptionalListener listener,
                            final AetherPrincipal principal, final String id) {
                        return ExceptionalResponse.failure();
                    }
                });
        final DailySummarizer failingJob = new DailySummarizer(entries, failing,
                catalog, summaries, posts, WorkingHours.defaults(), CLOCK);

        final ExceptionalResponse<Integer> first = failingJob.summarize();
        assertTrue(first.wasNoError());
        // Both days have entries that map, so both fail on the forced
        // append failure; the pass stops at the first failed day and
        // leaves no watermark at all.
        assertEquals(Integer.valueOf(0), first.response());
        assertTrue(summaries.findAll().response().isEmpty());

        // The healthy job retries from the same point and succeeds.
        final ExceptionalResponse<Integer> retry = summarizer.summarize();
        assertTrue(retry.wasNoError());
        assertEquals(Integer.valueOf(2), retry.response());
        assertEquals(2, summaries.findAll().response().size());
    }

    /**
     * A catalog read failure fails the whole pass with nothing
     * written (TODO item 19): no mapping, watermark, or post, and the
     * day is retried on the next run.
     *
     * @since 1.0.0
     */
    @Test
    public void catalogReadFailureFailsThePassWithoutWrites() {
        assertTrue(entries.append(entry("e1", "2026-12-04T18:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(30))))).wasNoError());
        catalog.seed(new SubTask("st-1", "Focus work"));
        catalog.fail();

        final ExceptionalResponse<Integer> ran = summarizer.summarize();
        assertTrue(ran.wasError());
        // Nothing written: the pass failed before any day was touched.
        assertTrue(mappings.findAll().response().isEmpty());
        assertTrue(summaries.findAll().response().isEmpty());
        assertTrue(posts.findAll().response().isEmpty());
    }

    /**
     * With Jira unconfigured (a null catalog), the job derives the
     * known sub-tasks from the mapping history itself: the latest
     * mappedAt wins per sub-task, and splits outside the history are
     * unmatched work (TODO item 19 follow-up).
     *
     * @since 1.0.0
     */
    @Test
    public void nullCatalogDerivesSubTasksFromMappingHistory() {
        assertTrue(mappings.append(new MappingRecord("map-1", "seed-1", "st-1",
                "Old title", Instant.parse("2026-12-01T15:00:00Z"))).wasNoError());
        assertTrue(mappings.append(new MappingRecord("map-2", "seed-2", "st-1",
                "Current title", Instant.parse("2026-12-05T15:00:00Z"))).wasNoError());
        assertTrue(entries.append(entry("e1", "2026-12-04T18:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(30)),
                        new SubTaskSplit("st-9", Duration.ofMinutes(10))))).wasNoError());
        final DailySummarizer noJira = new DailySummarizer(entries, mappings, null,
                summaries, posts, WorkingHours.defaults(), CLOCK);

        final ExceptionalResponse<Integer> ran = noJira.summarize();
        assertTrue(ran.wasNoError());
        // Both 2026-12-04 and 2026-12-05 are owed up to yesterday.
        assertEquals(Integer.valueOf(2), ran.response());

        // The st-1 split mapped with the latest-mappedAt title; the
        // st-9 split is outside the history, so the entry is unmatched
        // work batched into its day's post.
        final ExceptionalResponse<List<MappingRecord>> mapped = mappings.findAll();
        assertTrue(mapped.wasNoError());
        assertEquals(3, mapped.response().size());
        final MappingRecord e1 = findByEntry(mapped.response(), "e1");
        assertEquals("st-1", e1.subTaskId());
        assertEquals("Current title", e1.subTaskTitle());

        final ExceptionalResponse<List<UnmatchedPost>> stored = posts.findAll();
        assertTrue(stored.wasNoError());
        assertEquals(1, stored.response().size());
        assertEquals(List.of("e1"), stored.response().get(0).entryIds());
    }

    /**
     * The filesystem store path persists {@code LocalDate} fields
     * (issue #18): a summarization pass over a filesystem-backed
     * store graph writes watermarks and unmatched posts carrying
     * {@code LocalDate} days, and a reopened store graph reads them
     * back with the same values. This is the regression test for the
     * Aether 1.0.1 Gson configuration; before that release the
     * append failed with a Gson reflection error on
     * {@code java.time.LocalDate}.
     *
     * @since 1.1.0
     */
    @Test
    public void filesystemStoresPersistLocalDateDaysAcrossRestart() throws Exception {
        final Path root = temporary.newFolder().toPath();
        final HeedStoreGraph first = HeedStoreFactory.create(true, root);
        assertTrue(first.entries().append(entry("e1", "2026-12-03T20:00:00Z",
                List.of(new SubTaskSplit("st-1", Duration.ofMinutes(30))))).wasNoError());
        assertTrue(first.entries().append(entry("e2", "2026-12-04T19:00:00Z",
                List.of())).wasNoError());

        final DailySummarizer job = new DailySummarizer(first.entries(), first.mappings(),
                new FakeSubTaskCatalog().seed(new SubTask("st-1", "Focus work")),
                first.summaries(), first.unmatchedPosts(), WorkingHours.defaults(), CLOCK);
        final ExceptionalResponse<Integer> ran = job.summarize();
        assertTrue(ran.wasNoError());
        assertEquals(Integer.valueOf(3), ran.response());

        // Reopen the same data directory: the persisted watermarks
        // and posts must read back with their LocalDate days intact.
        final HeedStoreGraph reopened = HeedStoreFactory.create(true, root);
        final ExceptionalResponse<List<DailySummary>> watermarks = reopened.summaries().findAll();
        assertTrue(watermarks.wasNoError());
        assertEquals(List.of(LocalDate.of(2026, 12, 3), LocalDate.of(2026, 12, 4),
                        LocalDate.of(2026, 12, 5)),
                watermarks.response().stream().map(DailySummary::day).sorted().toList());
        final ExceptionalResponse<List<UnmatchedPost>> stored = reopened.unmatchedPosts().findAll();
        assertTrue(stored.wasNoError());
        assertEquals(1, stored.response().size());
        assertEquals(LocalDate.of(2026, 12, 4), stored.response().get(0).day());
        assertEquals(List.of("e2"), stored.response().get(0).entryIds());
    }

    private CheckInEntry entry(final String id, final String timestamp,
            final List<SubTaskSplit> splits) {
        final Instant at = Instant.parse(timestamp);
        return new CheckInEntry(id, at, CHICAGO, "notes for " + id,
                at.minus(Duration.ofMinutes(30)), at, splits, null, true);
    }

    private static MappingRecord findByEntry(final List<MappingRecord> records,
            final String entryId) {
        return records.stream()
                .filter(record -> record.entryId().equals(entryId))
                .findFirst()
                .orElseThrow();
    }
}
