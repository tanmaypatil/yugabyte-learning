-- Strategy B, hot path: post the customer side only. The clearing side waits for summary posting.
\set acct random(1, 100000)
\set amt random(100, 500000)
\set pid random(1, 1000000000)
BEGIN;
INSERT INTO journal_entries (payment_id, account_id, amount_cents) VALUES (:pid, :acct, :amt);
UPDATE accounts SET balance = balance + :amt, updated_at = now() WHERE account_id = :acct;
COMMIT;
