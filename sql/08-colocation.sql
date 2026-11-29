-- Experiment 8: colocation. Many small tables share ONE tablet.
-- Run with:  scripts/sql.sh sql/08-colocation.sql
DROP DATABASE IF EXISTS refdata;
CREATE DATABASE refdata WITH COLOCATION = true;
\c refdata

-- Small reference tables: colocated by default in a colocated database.
CREATE TABLE originators (originator_id bigint PRIMARY KEY, company_name text NOT NULL, company_id char(10) NOT NULL);
CREATE TABLE odfi_banks  (routing char(9) PRIMARY KEY, bank_name text NOT NULL);
CREATE TABLE holidays    (day date PRIMARY KEY, name text NOT NULL);   -- Fed holidays: no settlement

-- A big, write-heavy table opts out and gets its own tablets.
CREATE TABLE payment_events (event_id bigint PRIMARY KEY, payload text) WITH (COLOCATION = false) SPLIT INTO 3 TABLETS;

INSERT INTO originators SELECT g, 'Originator ' || g, lpad(g::text, 10, '0') FROM generate_series(1, 1000) g;
INSERT INTO odfi_banks  SELECT lpad(g::text, 9, '0'), 'Bank ' || g FROM generate_series(1, 200) g;
INSERT INTO holidays VALUES ('2026-12-25', 'Christmas Day'), ('2027-01-01', 'New Year''s Day'), ('2027-01-18', 'MLK Day');

-- is_colocated = t, and they share one colocation tablet (tablegroup_oid is the same).
SELECT c.relname, p.num_tablets, p.is_colocated, p.tablegroup_oid
FROM pg_class c, yb_table_properties(c.oid) p
WHERE c.relname IN ('originators', 'odfi_banks', 'holidays', 'payment_events')
ORDER BY 1;

-- A join across colocated tables: each side is ONE read request to the same tablet.
EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT o.company_name, b.bank_name
FROM originators o
JOIN odfi_banks b ON b.routing = lpad((o.originator_id % 200 + 1)::text, 9, '0')
WHERE o.originator_id < 50;
