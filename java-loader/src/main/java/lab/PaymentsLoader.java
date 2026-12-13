package lab;

import com.zaxxer.hikari.HikariConfig;
import com.zaxxer.hikari.HikariDataSource;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.LongAdder;
import java.util.ArrayList;
import java.util.List;

/**
 * Loads synthetic NACHA entry-detail rows into the experiment-2 payments table.
 *
 * Uses the YugabyteDB smart driver with load-balance=true, so connections spread
 * across all tservers, and prints which node each connection landed on.
 *
 * Config via env: YB_URL, ROWS (default 1_000_000), THREADS (8), BATCH (1000),
 * Metrics for Prometheus on METRICS_PORT (9464, 0 = off): see Metrics (experiment 11).
 * SHAPE (narrow | wide | split | hybrid | typed). narrow = the 12-column payments table (experiment 6);
 * wide, split, hybrid and typed are the experiment 6b shapes (see WideRows).
 */
public final class PaymentsLoader {

    private static final String INSERT = """
        INSERT INTO payments (payment_id, payment_type, debit_mop, credit_mop, file_id, batch_number,
                              trace_number, transaction_code, receiving_dfi, dfi_account,
                              amount_cents, individual_name)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (payment_id) DO NOTHING
        """;

    public static void main(String[] args) throws Exception {
        String url = env("YB_URL",
            "jdbc:yugabytedb://yb-1:5433,yb-2:5433,yb-3:5433/yugabyte?load-balance=true&reWriteBatchedInserts=true");
        long rows = Long.parseLong(env("ROWS", "1000000"));
        int threads = Integer.parseInt(env("THREADS", "8"));
        int batch = Integer.parseInt(env("BATCH", "1000"));
        String shape = env("SHAPE", "narrow");

        HikariConfig cfg = new HikariConfig();
        cfg.setDriverClassName("com.yugabyte.Driver");
        cfg.setJdbcUrl(url);
        cfg.setUsername("yugabyte");
        cfg.setPassword(env("YB_PASSWORD", ""));  // lab cluster runs without auth
        cfg.setMaximumPoolSize(threads);
        cfg.setMinimumIdle(threads);
        cfg.setPoolName("loader");
        Metrics metrics = Metrics.start(Integer.parseInt(env("METRICS_PORT", "9464")));
        if (metrics != null) cfg.setMetricRegistry(metrics.registry());   // hikaricp_connections_*

        try (HikariDataSource ds = new HikariDataSource(cfg)) {
            WideRows wide = shape.equals("narrow") ? null : WideRows.load(ds, shape);
            long start = maxId(ds, wide == null ? "payments" : wide.mainTable());
            System.out.printf("Loading %,d rows (%s) from payment_id %,d with %d threads, batch %d%n",
                rows, shape, start + 1, threads, batch);
            if (wide != null) wide.loadHeaders(ds, start + 1, start + rows);

            AtomicLong next = new AtomicLong(start + 1);
            long end = start + rows;
            LongAdder done = new LongAdder();
            LongAdder retries = new LongAdder();
            LongAdder reconnects = new LongAdder();
            Map<String, LongAdder> perNode = new ConcurrentHashMap<>();
            if (metrics != null) {
                metrics.watch("loader.retries", "Batches retried on 40001 / 40P01", retries);
                metrics.watch("loader.reconnects", "Connections replaced after their node went away", reconnects);
            }

            ExecutorService pool = Executors.newFixedThreadPool(threads);
            long t0 = System.nanoTime();
            List<Future<?>> futures = new ArrayList<>();
            for (int t = 0; t < threads; t++) {
                futures.add(pool.submit(() -> {
                    long from = next.getAndAdd(batch);
                    int lost = 0;
                    while (from <= end) {
                        // One connection per thread; if its node dies, take a new one from the pool
                        // (the smart driver routes it to a live node) and replay the batch in flight.
                        try (Connection c = ds.getConnection()) {
                            String node = serverAddr(c);
                            c.setAutoCommit(false);
                            try (PreparedStatement ps = c.prepareStatement(wide == null ? INSERT : wide.mainInsert());
                                 PreparedStatement ps2 = wide == null || wide.detailInsert() == null
                                     ? null : c.prepareStatement(wide.detailInsert())) {
                                while (from <= end) {
                                    long to = Math.min(from + batch - 1, end);
                                    long b0 = System.nanoTime();
                                    if (wide == null) insertWithRetry(c, ps, from, to, retries);
                                    else wide.insertWithRetry(c, ps, ps2, from, to, retries);
                                    if (metrics != null) metrics.batchDone(to - from + 1, System.nanoTime() - b0);
                                    long n = to - from + 1;
                                    done.add(n);
                                    perNode.computeIfAbsent(node, k -> new LongAdder()).add(n);
                                    from = next.getAndAdd(batch);
                                }
                            }
                        } catch (SQLException e) {
                            if (!connectionLost(e) || ++lost > 30) throw e;
                            reconnects.increment();
                            System.out.printf("  connection lost (%s: %s), reconnecting%n", e.getSQLState(), e.getMessage());
                            Thread.sleep(1000);
                        }
                    }
                    return null;
                }));
            }
            Thread progress = Thread.ofVirtual().start(() -> {
                try {
                    while (true) {
                        Thread.sleep(2000);
                        double s = (System.nanoTime() - t0) / 1e9;
                        System.out.printf("  %,d rows  %.0f rows/s%n", done.sum(), done.sum() / s);
                    }
                } catch (InterruptedException ignored) { }
            });
            try {
                for (Future<?> f : futures) f.get();
            } finally {
                pool.shutdownNow();   // a failed worker must not leave the others (and the JVM) running
                progress.interrupt();
            }

            double secs = (System.nanoTime() - t0) / 1e9;
            System.out.printf("Done: %,d rows in %.1fs = %,.0f rows/s, %d retried batches, %d reconnects%n",
                done.sum(), secs, done.sum() / secs, retries.sum(), reconnects.sum());
            System.out.println("Rows written per node the connection landed on:");
            perNode.forEach((k, v) -> System.out.printf("  %-10s %,d%n", k, v.sum()));
            if (metrics != null) metrics.linger(Integer.parseInt(env("METRICS_LINGER", "10")));
        }
    }

    private static void insertWithRetry(Connection c, PreparedStatement ps, long from, long to,
                                        LongAdder retries) throws Exception {
        for (int attempt = 1; ; attempt++) {
            try {
                for (long id = from; id <= to; id++) {
                    // Same mix as sql/02-load.sql: 5% RTN, 15% DD, 80% CT.
                    boolean rtn = id % 20 == 0, inbound = id % 5 == 0;
                    ps.setLong(1, id);
                    ps.setString(2, rtn ? "NACHA_RTN" : inbound ? "NACHA_DD" : "NACHA_CT");
                    ps.setString(3, inbound ? "NACHA" : "BOOK");   // debit_mop
                    ps.setString(4, inbound ? "BOOK" : "NACHA");   // credit_mop
                    ps.setLong(5, 1 + id / 100_000);
                    ps.setInt(6, (int) (1 + (id % 100_000) / 1000));
                    ps.setString(7, "01100001" + String.format("%07d", id % 10_000_000));
                    ps.setShort(8, (short) (rtn ? 21 : inbound ? 27 : 22));
                    ps.setString(9, String.format("%09d", (id * 7919) % 999_999_999));
                    ps.setString(10, String.format("%012d", (id * 104_729) % 99_999_999_999L));
                    ps.setLong(11, (id * 37) % 500_000 + 100);
                    ps.setString(12, "CUSTOMER " + (id % 100_000));
                    ps.addBatch();
                }
                ps.executeBatch();
                c.commit();
                return;
            } catch (SQLException e) {
                if (!retryInPlace(e, attempt)) throw e;   // connection lost: the worker reconnects
                c.rollback();
                ps.clearBatch();
                retries.increment();
                Thread.sleep(Math.min(100L * attempt, 2000));
            }
        }
    }

    /**
     * Retry the batch on the same connection? Yes for transient errors: 40001 serialization,
     * 40P01 deadlock, and server-side errors (XX..., 57..., 58...) such as an RPC timing out
     * while a tablet leader fails over (experiment 11). No for data and SQL errors, and not
     * when the connection itself is lost. Up to 10 attempts; replays are safe (ON CONFLICT).
     */
    static boolean retryInPlace(SQLException e, int attempt) {
        if (connectionLost(e) || attempt >= 10) return false;
        String st = e.getSQLState();
        if (st == null) return false;
        return st.equals("40001") || st.equals("40P01")
            || st.startsWith("XX") || st.startsWith("57") || st.startsWith("58");
    }

    /**
     * The connection or its node is gone: 08xxx (connection exception), 57P01 (server shutting down),
     * or the pool's own "Connection is closed". Safe to replay the batch on a new connection because
     * every INSERT is ON CONFLICT DO NOTHING: a batch that did commit before the failure is skipped.
     */
    static boolean connectionLost(SQLException e) {
        for (Throwable t = e; t != null; t = t.getCause()) {
            if (t instanceof SQLException s) {
                String st = s.getSQLState();
                if (st != null && (st.startsWith("08") || st.equals("57P01"))) return true;
                if (String.valueOf(s.getMessage()).contains("Connection is closed")) return true;
            }
        }
        return false;
    }

    private static long maxId(HikariDataSource ds, String table) throws Exception {
        try (Connection c = ds.getConnection(); Statement s = c.createStatement();
             ResultSet rs = s.executeQuery("SELECT coalesce(max(payment_id), 0) FROM " + table)) {
            rs.next();
            return rs.getLong(1);
        }
    }

    private static String serverAddr(Connection c) throws Exception {
        try (Statement s = c.createStatement();
             ResultSet rs = s.executeQuery("SELECT host(inet_server_addr())")) {
            rs.next();
            return rs.getString(1);
        }
    }

    static String env(String k, String def) {
        String v = System.getenv(k);
        return v == null || v.isBlank() ? def : v;
    }
}
