package lab;

import java.math.BigDecimal;
import java.sql.Connection;
import java.sql.Date;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Timestamp;
import java.sql.Types;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.atomic.LongAdder;
import javax.sql.DataSource;

/**
 * Experiment 6b rows for one of four shapes:
 *   wide   payments_wide (every field a column)
 *   split  payments_core + payments_detail (every non-core field in one JSONB)
 *   hybrid payments_hybrid (dense fields as columns, sparse groups in one JSONB column)
 *   typed  payments_tcore + payments_tdetail (split without JSONB: every detail field a typed column)
 *
 * Reads the column list from information_schema and builds each value from the payment id
 * and the column's position in payments_wide, with the same rules as lab_fill_expr() in
 * sql/06b-functions.sql, so a Java load and a SQL load write the same data.
 */
final class WideRows {

    record Col(String name, String type, int len, int pos) { }

    private final String shape;
    private final List<Col> all;      // payments_wide columns
    private final List<Col> core;     // real columns written to the main table (split, hybrid, typed)
    private final List<Col> detail;   // the rest: JSON (split, hybrid) or payments_tdetail columns (typed)

    private WideRows(String shape, List<Col> all, List<Col> core, List<Col> detail) {
        this.shape = shape; this.all = all; this.core = core; this.detail = detail;
    }

    static WideRows load(DataSource ds, String shape) throws SQLException {
        if (!List.of("wide", "split", "hybrid", "typed").contains(shape))
            throw new IllegalArgumentException("SHAPE must be narrow, wide, split, hybrid or typed, got " + shape);
        List<Col> all = columns(ds, "payments_wide");
        Set<String> coreNames = new HashSet<>();
        for (Col c : columns(ds, switch (shape) { case "hybrid" -> "payments_hybrid"; case "typed" -> "payments_tcore"; default -> "payments_core"; })) coreNames.add(c.name());
        List<Col> core = new ArrayList<>(), detail = new ArrayList<>();
        for (Col c : all) (coreNames.contains(c.name()) ? core : detail).add(c);
        return new WideRows(shape, all, core, detail);
    }

    String mainTable() {
        return switch (shape) { case "wide" -> "payments_wide"; case "split" -> "payments_core"; case "typed" -> "payments_tcore"; default -> "payments_hybrid"; };
    }

    String mainInsert() {
        List<Col> cols = shape.equals("wide") ? all : core;
        StringBuilder names = new StringBuilder(), marks = new StringBuilder();
        for (Col c : cols) {
            if (names.length() > 0) { names.append(", "); marks.append(", "); }
            names.append(c.name()); marks.append('?');
        }
        if (shape.equals("hybrid")) { names.append(", sparse"); marks.append(", ?::jsonb"); }
        // ON CONFLICT: a batch replayed after a lost connection may already be committed.
        return "INSERT INTO " + mainTable() + " (" + names + ") VALUES (" + marks + ") ON CONFLICT (payment_id) DO NOTHING";
    }

    String detailInsert() {
        if (shape.equals("typed")) {
            StringBuilder names = new StringBuilder("payment_id"), marks = new StringBuilder("?");
            for (Col c : detail) { names.append(", ").append(c.name()); marks.append(", ?"); }
            return "INSERT INTO payments_tdetail (" + names + ") VALUES (" + marks + ") ON CONFLICT (payment_id) DO NOTHING";
        }
        return shape.equals("split") ? "INSERT INTO payments_detail (payment_id, detail) VALUES (?, ?::jsonb) ON CONFLICT (payment_id) DO NOTHING" : null;
    }

    /** File and batch header rows, once each, via the same SQL function the SQL loader uses. */
    void loadHeaders(DataSource ds, long firstId, long lastId) throws SQLException {
        try (Connection c = ds.getConnection();
             PreparedStatement ps = c.prepareStatement("SELECT lab_load_headers(?, ?)")) {
            ps.setLong(1, firstId); ps.setLong(2, lastId); ps.execute();
        }
    }

    void insertWithRetry(Connection c, PreparedStatement ps, PreparedStatement ps2, long from, long to,
                         LongAdder retries) throws Exception {
        List<Col> mainCols = shape.equals("wide") ? all : core;
        for (int attempt = 1; ; attempt++) {
            try {
                for (long id = from; id <= to; id++) {
                    for (int i = 0; i < mainCols.size(); i++) bind(ps, i + 1, mainCols.get(i), id);
                    if (shape.equals("hybrid")) ps.setString(mainCols.size() + 1, json(id));
                    ps.addBatch();
                    if (ps2 != null) {
                        ps2.setLong(1, id);
                        if (shape.equals("typed"))
                            for (int i = 0; i < detail.size(); i++) bind(ps2, i + 2, detail.get(i), id);
                        else ps2.setString(2, json(id));
                        ps2.addBatch();
                    }
                }
                ps.executeBatch();
                if (ps2 != null) ps2.executeBatch();
                c.commit();
                return;
            } catch (SQLException e) {
                if (!PaymentsLoader.retryInPlace(e, attempt)) throw e;
                c.rollback(); ps.clearBatch(); if (ps2 != null) ps2.clearBatch();
                retries.increment();
                Thread.sleep(Math.min(100L * attempt, 2000));
            }
        }
    }

    // ---- value rules (mirror lab_fill_expr) ----

    private static boolean present(String col, long id) {
        if (col.startsWith("iat_")) return id % 50 == 0;
        if (col.startsWith("ret_")) return id % 20 == 0;
        if (col.startsWith("noc_")) return id % 100 == 0;
        if (col.startsWith("add_")) return id % 4 == 0;
        if (col.startsWith("ext_attr_")) return id % 10 < 3;
        return true;
    }

    private static Object value(Col c, long id) {
        switch (c.name()) {
            case "payment_id": return id;
            case "file_id": return 1 + (id - 1) / 100_000;
            case "batch_id": return 1 + (id - 1) / 1000;
            default:
        }
        if (!present(c.name(), id)) return null;
        long p = c.pos();
        return switch (c.type()) {
            case "smallint" -> (short) ((id + p) % 100);
            case "integer" -> (int) ((id * p) % 100_000);
            case "bigint" -> (id * p) % 1_000_000_000L;
            case "numeric" -> BigDecimal.valueOf((id * p) % 100_000, 2);
            case "boolean" -> (id + p) % 2 == 0;
            case "date" -> Date.valueOf(LocalDate.now().plusDays((id + p) % 30));
            case "timestamp with time zone" ->
                new Timestamp(System.currentTimeMillis() - ((id + p) % 86_400) * 1000);
            case "character" -> rpad("C" + p + "-" + id, c.len(), "ABCDEFGHIJKLMNOPQRSTUVWXYZ");
            default -> rpad("V" + p + "-" + id, Math.max(1, c.len() * 2 / 3), "abcdefghijklmnopqrstuvwxyz");
        };
    }

    private static void bind(PreparedStatement ps, int i, Col c, long id) throws SQLException {
        Object v = value(c, id);
        if (v == null) ps.setNull(i, Types.NULL);
        else ps.setObject(i, v);
    }

    /** The JSON columns (detail or sparse), NULLs left out (like jsonb_strip_nulls). Values here need no escaping. */
    private String json(long id) {
        StringBuilder sb = new StringBuilder(4096).append('{');
        for (Col c : detail) {
            Object v = value(c, id);
            if (v == null) continue;
            if (sb.length() > 1) sb.append(',');
            sb.append('"').append(c.name()).append("\":");
            if (v instanceof Number || v instanceof Boolean) sb.append(v);
            else if (v instanceof Timestamp t) sb.append('"').append(t.toInstant()).append('"');
            else sb.append('"').append(v).append('"');
        }
        return sb.append('}').toString();
    }

    /** PostgreSQL rpad: truncate to len, or pad by repeating fill. */
    private static String rpad(String s, int len, String fill) {
        if (s.length() >= len) return s.substring(0, len);
        StringBuilder sb = new StringBuilder(len).append(s);
        while (sb.length() < len) sb.append(fill, 0, Math.min(fill.length(), len - sb.length()));
        return sb.toString();
    }

    private static List<Col> columns(DataSource ds, String table) throws SQLException {
        List<Col> out = new ArrayList<>();
        try (Connection c = ds.getConnection(); PreparedStatement ps = c.prepareStatement("""
                SELECT column_name, data_type, coalesce(character_maximum_length, 0), ordinal_position
                FROM information_schema.columns
                WHERE table_schema = 'public' AND table_name = ? ORDER BY ordinal_position""")) {
            ps.setString(1, table);
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) out.add(new Col(rs.getString(1), rs.getString(2), rs.getInt(3), rs.getInt(4)));
            }
        }
        if (out.isEmpty()) throw new SQLException(table + " not found: run scripts/create-wide.sh first");
        return out;
    }
}
