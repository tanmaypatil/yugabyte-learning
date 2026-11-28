-- Experiment 5: hot-row contention on a settlement clearing account.
-- Every ACH credit posts: debit the clearing (settlement) account, credit a customer account.
DROP TABLE IF EXISTS journal_entries;
DROP TABLE IF EXISTS accounts;

CREATE TABLE accounts (
  account_id   bigint PRIMARY KEY,
  kind         text   NOT NULL,           -- 'CLEARING' or 'CUSTOMER'
  balance      bigint NOT NULL DEFAULT 0,
  updated_at   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE journal_entries (
  entry_id     bigserial,
  payment_id   bigint NOT NULL,
  account_id   bigint NOT NULL,
  amount_cents bigint NOT NULL,           -- + credit, - debit
  posted       boolean NOT NULL DEFAULT false,  -- summary-posted to the clearing account yet?
  created_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (entry_id HASH)
);
CREATE INDEX journal_unposted_idx ON journal_entries (posted, entry_id ASC) WHERE NOT posted;

INSERT INTO accounts VALUES (0, 'CLEARING', 0, now());              -- THE hot row
INSERT INTO accounts SELECT g, 'CUSTOMER', 0, now() FROM generate_series(1, 100000) g;
