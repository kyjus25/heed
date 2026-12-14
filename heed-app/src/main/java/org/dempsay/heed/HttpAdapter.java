package org.dempsay.heed;

import java.net.InetSocketAddress;

import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpHandler;
import com.sun.net.httpserver.HttpServer;

import org.dempsay.heed.core.config.HeedConfig;
import org.dempsay.utils.exceptional.api.ExceptionalResponse;
import org.dempsay.utils.exceptional.api.ExceptionalSupplier;

/**
 * Thin adapter over the JDK {@link HttpServer}; no framework.
 *
 * <p>Every context created here enforces the API key: requests without
 * a valid {@link ApiKeys#HEADER} key are answered 401 (PRD 5.3).
 *
 * @author Shawn Dempsay {@literal <shawn@dempsay.org>}
 * @since 1.0.0
 */
public final class HttpAdapter implements AutoCloseable {

    private static final System.Logger LOGGER = System.getLogger(
            HttpAdapter.class.getName());

    private final HttpServer server;
    private final ApiKeys apiKeys;

    private HttpAdapter(final HttpServer server, final ApiKeys apiKeys) {
        this.server = server;
        this.apiKeys = apiKeys;
    }

    /**
     * Starts a server bound to the configured interface.
     *
     * @param config service configuration
     * @return response wrapping the started adapter, or an error response
     * @since 1.0.0
     */
    public static ExceptionalResponse<HttpAdapter> start(final HeedConfig config) {
        return ExceptionalSupplier.of(() -> {
            final HttpServer server = HttpServer.create(
                    new InetSocketAddress(config.bindAddress(), config.port()), 0);
            server.start();
            return new HttpAdapter(server, new ApiKeys(config.apiKey()));
        }).execute();
    }

    /**
     * Returns the address the server is bound to.
     *
     * @return the bound address, including the actual port when an
     *         ephemeral port was configured
     * @since 1.0.0
     */
    public InetSocketAddress address() {
        return server.getAddress();
    }

    /**
     * Returns the API keys accepted by this service instance.
     *
     * @return the key registry for this adapter
     * @since 1.0.0
     */
    public ApiKeys apiKeys() {
        return apiKeys;
    }

    /**
     * Creates a context whose handler is not API-key protected.
     *
     * <p>The handler runs inside the same {@link ExceptionalSupplier}
     * guard as {@link #createContext(String, HttpHandler)}: any
     * exception escaping it is logged and answered 500, so the JDK
     * server can never close the connection with zero bytes and no
     * response.
     *
     * @param path context path
     * @param handler handler to run
     * @since 1.1.0
     */
    public void createUnauthenticatedContext(final String path,
            final HttpHandler handler) {
        server.createContext(path, (final HttpExchange exchange) -> {
            guardHandler(path, handler, exchange);
        });
    }

    /**
     * Creates a context whose handler runs only for requests carrying a
     * valid API key; all other requests are answered 401.
     *
     * <p>The handler runs inside an {@link ExceptionalSupplier} guard:
     * any exception escaping it is logged and answered 500, so the JDK
     * server can never close the connection with zero bytes and no
     * response.
     *
     * @param path context path, e.g. {@code /events}
     * @param handler handler to run for authenticated requests
     * @since 1.0.0
     */
    public void createContext(final String path, final HttpHandler handler) {
        server.createContext(path, (final HttpExchange exchange) -> {
            if (!apiKeys.isValid(exchange.getRequestHeaders().getFirst(ApiKeys.HEADER))) {
                exchange.sendResponseHeaders(401, -1);
                exchange.close();
                return;
            }
            guardHandler(path, handler, exchange);
        });
    }

    /**
     * Runs the handler inside the exception guard: any escaping
     * exception is logged and answered 500. The 500 send itself runs
     * inside its own guard and is skipped when the response is already
     * committed, so the guard can never throw out of the JDK server's
     * worker thread.
     *
     * @param path context path, for the log message
     * @param handler handler to run
     * @param exchange exchange to run the handler against
     * @since 1.1.0
     */
    private static void guardHandler(final String path, final HttpHandler handler,
            final HttpExchange exchange) {
        final ExceptionalResponse<Boolean> handled = ExceptionalSupplier
                .of(() -> {
                    handler.handle(exchange);
                    return Boolean.TRUE;
                })
                .with(error -> LOGGER.log(System.Logger.Level.ERROR,
                        "Handler for " + path + " failed", error))
                .execute();
        if (handled.wasError()) {
            sendFailure(exchange);
        }
    }

    /**
     * Answers a failed exchange with 500, guarded so the send itself
     * can never throw: a committed response or a vanished client is
     * logged and skipped rather than escaping to the JDK server.
     *
     * @param exchange exchange whose handler failed
     * @since 1.1.0
     */
    private static void sendFailure(final HttpExchange exchange) {
        ExceptionalSupplier.of(() -> {
            if (exchange.getResponseCode() != -1) {
                // The handler already sent a response; there is nothing
                // left to answer, and sendResponseHeaders would throw.
                return Boolean.FALSE;
            }
            exchange.sendResponseHeaders(500, -1);
            exchange.close();
            return Boolean.TRUE;
        }).with(error -> LOGGER.log(System.Logger.Level.WARNING,
                "Could not send the 500 failure response", error)).execute();
    }

    /**
     * Stops the server and releases its listening socket.
     *
     * @since 1.0.0
     */
    @Override
    public void close() {
        server.stop(0);
    }
}
