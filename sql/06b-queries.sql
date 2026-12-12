-- Experiment 6b: the same work against each shape. Run after loading the same N rows into each:
--   scripts/sql.sh sql/06b-queries.sql
-- Each query prints its time. Run the file twice and use the second run (the first warms caches).
\timing on
\pset pager off

\echo '== Q1. Read 1,000 whole payments by id (a repair screen, an API "get payment")'
\echo '-- wide'
SELECT count(*), sum(length(w::text)) AS bytes FROM payments_wide w
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1001, 2000)::bigint));
\echo '-- split: core joined to detail'
SELECT count(*), sum(length(c::text) + length(d.detail::text)) AS bytes
  FROM payments_core c JOIN payments_detail d USING (payment_id)
 WHERE c.payment_id = ANY (ARRAY(SELECT generate_series(1001, 2000)::bigint));
\echo '-- hybrid'
SELECT count(*), sum(length(h::text)) AS bytes FROM payments_hybrid h
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1001, 2000)::bigint));
\echo '-- typed: core joined to typed detail'
SELECT count(*), sum(length(c::text) + length(d::text)) AS bytes
  FROM payments_tcore c JOIN payments_tdetail d USING (payment_id)
 WHERE c.payment_id = ANY (ARRAY(SELECT generate_series(1001, 2000)::bigint));

\echo '== Q2. Read 1,000 payments, only the 3 fields posting needs'
\echo '-- wide'
SELECT count(*), sum(amount_cents) FROM payments_wide
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1001, 2000)::bigint));
\echo '-- split (core only)'
SELECT count(*), sum(amount_cents) FROM payments_core
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1001, 2000)::bigint));
\echo '-- hybrid'
SELECT count(*), sum(amount_cents) FROM payments_hybrid
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1001, 2000)::bigint));
\echo '-- typed (core only)'
SELECT count(*), sum(amount_cents) FROM payments_tcore
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1001, 2000)::bigint));

\echo '== Q3. Summary for posting: totals per effective date and SEC code (full scan + join to batch headers)'
\echo '-- wide'
SELECT b.effective_entry_date, b.sec_code, count(*), sum(p.amount_cents)
  FROM payments_wide p JOIN payment_batch b USING (batch_id) GROUP BY 1, 2 ORDER BY 1, 2 LIMIT 3;
\echo '-- split (core only)'
SELECT b.effective_entry_date, b.sec_code, count(*), sum(p.amount_cents)
  FROM payments_core p JOIN payment_batch b USING (batch_id) GROUP BY 1, 2 ORDER BY 1, 2 LIMIT 3;
\echo '-- hybrid'
SELECT b.effective_entry_date, b.sec_code, count(*), sum(p.amount_cents)
  FROM payments_hybrid p JOIN payment_batch b USING (batch_id) GROUP BY 1, 2 ORDER BY 1, 2 LIMIT 3;
\echo '-- typed (core only)'
SELECT b.effective_entry_date, b.sec_code, count(*), sum(p.amount_cents)
  FROM payments_tcore p JOIN payment_batch b USING (batch_id) GROUP BY 1, 2 ORDER BY 1, 2 LIMIT 3;

\echo '== Q4. Find IAT payments for one destination country (a sparse field: real column vs JSONB)'
\echo '-- wide (column)'
SELECT count(*) FROM payments_wide WHERE iat_iso_destination_country IS NOT NULL;
\echo '-- split (detail JSONB)'
SELECT count(*) FROM payments_detail WHERE detail ? 'iat_iso_destination_country';
\echo '-- hybrid (sparse JSONB)'
SELECT count(*) FROM payments_hybrid WHERE sparse ? 'iat_iso_destination_country';
\echo '-- typed (column in the detail table)'
SELECT count(*) FROM payments_tdetail WHERE iat_iso_destination_country IS NOT NULL;

\echo '== Q5. Status update RECEIVED -> POSTED for 10,000 payments, one transaction'
\echo '-- wide'
UPDATE payments_wide SET status = 'POSTED', posted_at = now(), row_version = row_version + 1
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- split (core only: the hot table)'
UPDATE payments_core SET status = 'POSTED', posted_at = now(), row_version = row_version + 1
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- hybrid'
UPDATE payments_hybrid SET status = 'POSTED', posted_at = now(), row_version = row_version + 1
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- typed (core only: the hot table)'
UPDATE payments_tcore SET status = 'POSTED', posted_at = now(), row_version = row_version + 1
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));

\echo '== Q5b. Update one cold field (ofac_status) for the same 10,000 payments'
\echo '-- wide (column)'
UPDATE payments_wide SET ofac_status = 'CLEARED'
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- split (key inside the ~3 KB detail JSONB: the whole document is rewritten)'
UPDATE payments_detail SET detail = jsonb_set(detail, '{ofac_status}', '"CLEARED"')
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- hybrid (column: ofac_status is a dense field in hybrid)'
UPDATE payments_hybrid SET ofac_status = 'CLEARED'
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- typed (column in the detail table)'
UPDATE payments_tdetail SET ofac_status = 'CLEARED'
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));

\echo '== Q5c. Update one sparse field (ext_attr_01) for the same 10,000 payments (set on ~30% of rows, added on the rest)'
\echo '-- wide (column)'
UPDATE payments_wide SET ext_attr_01 = 'REVIEWED'
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- split (key inside the detail JSONB)'
UPDATE payments_detail SET detail = jsonb_set(detail, '{ext_attr_01}', '"REVIEWED"')
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- hybrid (key inside the small sparse JSONB)'
UPDATE payments_hybrid SET sparse = jsonb_set(sparse, '{ext_attr_01}', '"REVIEWED"')
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
\echo '-- typed (column in the detail table)'
UPDATE payments_tdetail SET ext_attr_01 = 'REVIEWED'
 WHERE payment_id = ANY (ARRAY(SELECT generate_series(1, 10000)::bigint));
