-- Strategy A: every payment touches the clearing account row in the same transaction.
\set acct random(1, 100000)
\set amt random(100, 500000)
\set pid random(1, 1000000000)
BEGIN;
INSERT INTO journal_entries (payment_id, account_id, amount_cents, posted) VALUES (:pid, :acct, :amt, true);
UPDATE accounts SET balance = balance + :amt, updated_at = now() WHERE account_id = :acct;
UPDATE accounts SET balance = balance - :amt, updated_at = now() WHERE account_id = 0;
COMMIT;
