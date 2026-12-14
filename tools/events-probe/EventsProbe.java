/// Diagnostic CLI: POST one presence event to a Heed service's
/// `/events` endpoint, independently of the Swift agent, to isolate
/// network-path failures (e.g. endpoint-security filtering on managed
/// machines).
///
/// Build (Java 21+, no dependencies):
///
/// ```sh
/// javac EventsProbe.java
/// ```
///
/// Run:
///
/// ```sh
/// java EventsProbe.java                       # default base URL
/// java EventsProbe.java http://10.6.66.221:18765
/// ```
///
/// The API key is read from the first source that supplies a non-empty
/// value, mirroring the Swift agent's chain minus the Keychain: the
/// `HEED_API_KEY` environment variable, then `~/.config/heed/api-key`.
///
/// Exit status: 0 when the service answered 200, 1 otherwise (including
/// any transport failure, which is printed with its full cause chain).
public final class EventsProbe {

    private static final String DEFAULT_BASE_URL = "http://10.6.66.221:18765";
    private static final String API_KEY_ENV = "HEED_API_KEY";
    private static final String API_KEY_FILE =
            System.getProperty("user.home") + "/.config/heed/api-key";

    private EventsProbe() {
    }

    public static void main(final String[] arguments) {
        final String baseUrl = arguments.length == 0
                ? DEFAULT_BASE_URL : arguments[0].replaceAll("/+$", "");
        final String url = baseUrl + "/events";
        final String apiKey;
        try {
            apiKey = readApiKey();
        } catch (final Exception failure) {
            System.err.println("FATAL: no API key available: " + describe(failure));
            System.exit(1);
            return;
        }
        final String body = """
                [{"id":"%s","type":"active","timestamp":"%s","zone":"%s"}]
                """.formatted(java.util.UUID.randomUUID(),
                        java.time.Instant.now(),
                        java.time.ZoneId.systemDefault()).trim();

        System.out.println("POST " + url);
        System.out.println("X-Heed-Api-Key: " + mask(apiKey));
        System.out.println("Content-Type: application/json");
        System.out.println("Body: " + body);

        final java.net.http.HttpRequest request = java.net.http.HttpRequest.newBuilder()
                .uri(java.net.URI.create(url))
                .timeout(java.time.Duration.ofSeconds(15))
                .header("X-Heed-Api-Key", apiKey)
                .header("Content-Type", "application/json")
                .POST(java.net.http.HttpRequest.BodyPublishers.ofString(body))
                .build();
        try {
            final java.net.http.HttpResponse<String> response =
                    java.net.http.HttpClient.newHttpClient()
                            .send(request, java.net.http.HttpResponse.BodyHandlers.ofString());
            System.out.println("Response status: " + response.statusCode());
            System.out.println("Response body: " + response.body());
            if (response.statusCode() != 200) {
                System.exit(1);
            }
        } catch (final Exception failure) {
            System.err.println("FAILED: " + describe(failure));
            System.exit(1);
        }
    }

    /// Returns the key from the first source that supplies a non-empty
    /// value: `HEED_API_KEY`, then `~/.config/heed/api-key`.
    private static String readApiKey() throws java.io.IOException {
        final String fromEnv = System.getenv(API_KEY_ENV);
        if (fromEnv != null && !fromEnv.isBlank()) {
            System.out.println("API key source: " + API_KEY_ENV + " environment variable");
            return fromEnv.trim();
        }
        final java.nio.file.Path path = java.nio.file.Path.of(API_KEY_FILE);
        if (java.nio.file.Files.isReadable(path)) {
            final String fromFile = java.nio.file.Files.readString(path).trim();
            if (!fromFile.isEmpty()) {
                System.out.println("API key source: " + API_KEY_FILE);
                return fromFile;
            }
        }
        throw new java.io.IOException(
                "neither " + API_KEY_ENV + " nor " + API_KEY_FILE + " supplied a key");
    }

    /// Prints the exception, its message, and the full cause chain.
    private static String describe(final Throwable failure) {
        final StringBuilder report = new StringBuilder();
        Throwable current = failure;
        while (current != null) {
            if (report.length() > 0) {
                report.append("Caused by: ");
            }
            report.append(current.getClass().getName())
                    .append(": ")
                    .append(current.getMessage() == null ? "(no message)" : current.getMessage());
            current = current.getCause();
        }
        return report.toString();
    }

    /// Shows only the first four characters of the key so logs and
    /// terminal output do not leak the secret.
    private static String mask(final String key) {
        return key.length() <= 4 ? "****" : key.substring(0, 4) + "****";
    }
}