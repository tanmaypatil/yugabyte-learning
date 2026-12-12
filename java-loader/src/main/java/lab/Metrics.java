package lab;

import com.sun.net.httpserver.HttpServer;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.FunctionCounter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import io.micrometer.prometheus.PrometheusConfig;
import io.micrometer.prometheus.PrometheusMeterRegistry;

import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.LongAdder;

/**
 * Experiment 11: the loader's own metrics, served at http://yblab-loader:9464/metrics for Prometheus.
 *   loader_rows_total              rows committed
 *   loader_batch_seconds_*         time per batch (insert + commit), as a histogram for p50/p99
 *   loader_retries_total           batches retried on 40001 / 40P01
 *   loader_reconnects_total        connections replaced after their node went away
 *   hikaricp_connections_*         pool: active, idle, pending (threads waiting for a connection)
 */
final class Metrics {

    private final PrometheusMeterRegistry registry = new PrometheusMeterRegistry(PrometheusConfig.DEFAULT);
    private final HttpServer server;
    private final Counter rows;
    private final Timer batch;

    private Metrics(int port) throws Exception {
        rows = Counter.builder("loader.rows").description("Rows committed").register(registry);
        batch = Timer.builder("loader.batch").description("Batch insert + commit")
            .publishPercentileHistogram().register(registry);
        server = HttpServer.create(new InetSocketAddress(port), 0);
        server.createContext("/metrics", ex -> {
            byte[] body = registry.scrape().getBytes(StandardCharsets.UTF_8);
            ex.getResponseHeaders().add("Content-Type", "text/plain; version=0.0.4");
            ex.sendResponseHeaders(200, body.length);
            try (OutputStream os = ex.getResponseBody()) { os.write(body); }
        });
        server.start();
    }

    /** Null when port is 0 (metrics off). */
    static Metrics start(int port) throws Exception {
        if (port <= 0) return null;
        Metrics m = new Metrics(port);
        System.out.printf("Metrics on :%d/metrics%n", port);
        return m;
    }

    MeterRegistry registry() { return registry; }

    void watch(String name, String description, LongAdder counter) {
        FunctionCounter.builder(name, counter, LongAdder::sum).description(description).register(registry);
    }

    void batchDone(long n, long nanos) {
        rows.increment(n);
        batch.record(nanos, TimeUnit.NANOSECONDS);
    }

    /** Keep serving for a few seconds after the load, so Prometheus scrapes the final numbers. */
    void linger(int seconds) throws InterruptedException {
        if (seconds > 0) Thread.sleep(seconds * 1000L);
        server.stop(0);
    }
}
