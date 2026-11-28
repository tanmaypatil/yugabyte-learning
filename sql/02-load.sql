-- Load :n payments starting after the current max id, in one statement.
-- Usage (via psql variables):  scripts/load-payments.sh 100   or   scripts/load-payments.sh 1000000
INSERT INTO payments (payment_id, file_id, batch_number, trace_number, transaction_code,
                      receiving_dfi, dfi_account, amount_cents, individual_name, created_at)
SELECT id,
       1 + id / 100000,                                   -- 100k payments per file
       1 + (id % 100000) / 1000,                          -- 1k entries per batch
       '01100001' || lpad((id % 10000000)::text, 7, '0'),
       CASE WHEN id % 5 = 0 THEN 27 ELSE 22 END,
       lpad(((id * 7919) % 999999999)::text, 9, '0'),
       lpad(((id * 104729) % 99999999999)::text, 12, '0'),
       (id * 37) % 500000 + 100,
       'CUSTOMER ' || (id % 100000),
       now() - make_interval(secs => (id % 86400))
FROM generate_series(:start::bigint + 1, :start::bigint + :n) AS id;
