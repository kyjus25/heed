package org.dempsay.heed;

import java.io.IOException;
import java.net.InetAddress;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.util.concurrent.CountDownLatch;

import org.dempsay.heed.api.WorkingHours;
import org.dempsay.heed.core.config.HeedConfig;
import org.dempsay.heed.core.port.CheckInEntryStore;
import org.dempsay.heed.core.port.MappingRecordStore;
import org.dempsay.heed.core.port.PresenceEventStore;
import org.dempsay.heed.core.port.PromptReplyStore;
import org.dempsay.heed.core.port.SubTaskCatalog;
import org.dempsay.heed.core.service.DailySummarizer;
import org.dempsay.heed.core.service.Scheduler;
import org.dempsay.heed.core.service.WeeklyRollup;
import org.dempsay.heed.store.HeedStoreFactory;
import org.dempsay.heed.store.HeedStoreGraph;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;

/** Production entry point for the container and foreground service. */
public final class HeedLauncher {
    private static final System.Logger LOGGER = System.getLogger(HeedLauncher.class.getName());
    private static final CountDownLatch STOP = new CountDownLatch(1);

    private HeedLauncher() {
    }

    public static void main(final String[] arguments) throws Exception {
        if (arguments.length == 1 && "--probe".equals(arguments[0])) {
            HealthProbe.main(arguments);
            return;
        }
        final HeedConfig config = configuration();
        final Clock clock = Clock.systemUTC();
        final HeedStoreGraph stores = HeedStoreFactory.create(true, config.dataDirectory());
        final PresenceEventStore events = stores.presenceEvents();
        final CheckInEntryStore entries = stores.entries();
        final MappingRecordStore mappings = stores.mappings();
        final PromptReplyStore replies = stores.replies();
        final SubTaskCatalog catalog = JiraSubTaskCatalog.fromEnvironment();
        final SubTaskCatalog rollupCatalog = catalog == null
                ? () -> org.dempsay.utils.exceptional.api.ExceptionalResponse.success(
                        java.util.List.of()) : catalog;
        final OllamaClient ollama = new OllamaClient(config.ollamaUrl(),
                config.ollamaModel(), OllamaClient.DEFAULT_TIMEOUT);
        final DailySummarizer summarizer = new DailySummarizer(entries, mappings,
                catalog, stores.summaries(), stores.unmatchedPosts(), config.workingHours(), clock);
        final HttpAdapter adapter = HttpAdapter.start(config).response();
        final StateEndpoint state = new StateEndpoint(events, entries, mappings,
                catalog, replies, new StateEndpoint.Runtime(
                        new Scheduler(config.workingHours(), config.inputLull()), clock, ollama));
        adapter.createUnauthenticatedContext("/health", new HealthEndpoint());
        final ExceptionalResponse<TimelineEndpoint> timeline =
                TimelineEndpoint.create(config.workingHours().zone());
        if (timeline.wasError()) {
            LOGGER.log(System.Logger.Level.ERROR,
                    "Timeline resource could not be loaded; /timeline will not be served");
        } else {
            // Unauthenticated because the static timeline shell contains no
            // data; all data fetches require the X-Heed-Api-Key header.
            adapter.createUnauthenticatedContext("/timeline", timeline.response());
        }
        adapter.createContext("/state", state);
        adapter.createContext("/events", new PresenceEventsEndpoint(events, clock,
                config.maxClockSkew(), summarizer, config.workingHours().zone()));
        adapter.createContext("/entries", new CheckInEntriesEndpoint(entries, events,
                clock, config.maxClockSkew(), ollama, config.workingHours().zone()));
        adapter.createContext("/replies", new PromptRepliesEndpoint(replies, clock,
                config.maxClockSkew()));
        adapter.createContext("/week", new WeekEndpoint(new WeeklyRollup(entries,
                mappings, rollupCatalog, config.workingHours(), clock),
                config.workingHours().zone()));
        Runtime.getRuntime().addShutdownHook(new Thread(STOP::countDown));
        STOP.await();
        adapter.close();
    }

    private static HeedConfig configuration() throws IOException {
        final String keyFile = env("HEED_API_KEY_FILE", "/run/secrets/heed_api_key");
        final String key = Files.readString(Path.of(keyFile)).trim();
        if (key.isBlank()) {
            throw new IllegalArgumentException("HEED_API_KEY_FILE is empty");
        }
        final InetAddress bind = InetAddress.getByName(env("HEED_BIND_ADDRESS", "127.0.0.1"));
        final int port = Integer.parseInt(env("HEED_PORT", "18765"));
        final Path data = Path.of(env("HEED_DATA_DIR", "/data"));
        final String ollama = env("HEED_OLLAMA_URL", "http://host.docker.internal:11434");
        final String model = env("HEED_OLLAMA_MODEL", HeedConfig.DEFAULT_OLLAMA_MODEL);
        final String zone = env("HEED_TIME_ZONE", "America/Chicago");
        final WorkingHours hours = new WorkingHours(WorkingHours.defaults().days(),
                WorkingHours.defaults().start(), WorkingHours.defaults().end(),
                java.time.ZoneId.of(zone));
        return new HeedConfig(bind, port, data, hours, ollama, model, key,
                HeedConfig.DEFAULT_IDLE_THRESHOLD, HeedConfig.DEFAULT_MAX_CLOCK_SKEW,
                HeedConfig.DEFAULT_INPUT_LULL);
    }

    private static String env(final String name, final String fallback) {
        final String value = System.getenv(name);
        return value == null || value.isBlank() ? fallback : value;
    }
}
