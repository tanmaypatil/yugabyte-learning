-- Strategy B, summary posting: one update to the clearing account for everything unposted.
-- In a real pipeline this runs per NACHA batch or file, or every N seconds.
WITH moved AS (
  UPDATE journal_entries SET posted = true
  WHERE NOT posted
  RETURNING amount_cents
)
UPDATE accounts
SET balance = balance - (SELECT coalesce(sum(amount_cents), 0) FROM moved), updated_at = now()
WHERE account_id = 0;

-- Books must balance: clearing + all customers = 0, and nothing left unposted.
SELECT (SELECT sum(balance) FROM accounts) AS net_should_be_zero,
       (SELECT count(*) FROM journal_entries WHERE NOT posted) AS unposted;
