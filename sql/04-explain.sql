-- Experiment 4: EXPLAIN (ANALYZE, DIST) shows the storage-layer RPCs behind each plan node.
-- Run after experiment 2 (needs ~1M rows in payments).
\timing on

-- A. Point lookup on the hash primary key: 1 read request to 1 tablet.
EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT * FROM payments WHERE payment_id = 424242;

-- B. Range on a HASH key: cannot use the key order, so it fans out to every tablet.
EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT count(*) FROM payments WHERE payment_id BETWEEN 1000 AND 2000;

-- C. Filter on a non-key column with no index: full scan of all tablets.
EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT count(*) FROM payments WHERE trace_number = '011000010424242';

-- D. Add secondary indexes and compare. A range-sharded (ASC) index keeps order.
CREATE INDEX IF NOT EXISTS payments_trace_idx ON payments (trace_number HASH);
CREATE INDEX IF NOT EXISTS payments_file_batch_idx ON payments (file_id ASC, batch_number ASC);

EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT * FROM payments WHERE trace_number = '011000010424242';

-- E. Index scan vs index-only scan: INCLUDE every selected column to skip the hop to the table.
--    Note: payment_id must be INCLUDEd explicitly. The hidden row pointer (ybctid) is not enough.
EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT payment_id, amount_cents FROM payments WHERE file_id = 3 AND batch_number = 7;

DROP INDEX IF EXISTS payments_file_batch_cov_idx;
CREATE INDEX payments_file_batch_cov_idx
  ON payments (file_id ASC, batch_number ASC) INCLUDE (payment_id, amount_cents);

EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT payment_id, amount_cents FROM payments WHERE file_id = 3 AND batch_number = 7;

-- G. Count by payment type: no index, so a full scan with the GROUP BY pushed down per tablet.
EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT payment_type, debit_mop, credit_mop, count(*), sum(amount_cents)
FROM payments GROUP BY 1, 2, 3;

-- F. The NACHA batch control total: sum per batch, pushed down to storage.
EXPLAIN (ANALYZE, DIST, COSTS OFF)
SELECT batch_number, count(*), sum(amount_cents)
FROM payments WHERE file_id = 3 GROUP BY batch_number;
