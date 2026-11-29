-- Experiment 9: transactional outbox + change data capture (CDC).
DROP PUBLICATION IF EXISTS outbox_pub;
DROP TABLE IF EXISTS outbox;

-- Events the rest of the bank needs to hear about. Written in the SAME transaction as the
-- business change, so an event exists if and only if the change committed.
CREATE TABLE outbox (
  event_id      bigserial   PRIMARY KEY,
  aggregate_id  bigint      NOT NULL,          -- e.g. payment_id
  event_type    text        NOT NULL,          -- PaymentPosted, PaymentReturned, ...
  payload       jsonb       NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now()
);
-- Keep the default replica identity (CHANGE). See the guide for why not FULL.

CREATE PUBLICATION outbox_pub FOR TABLE outbox;

-- A replication slot remembers how far the consumer has read, so it can resume after a crash.
-- test_decoding prints readable text; Debezium / Kafka Connect would use pgoutput.
SELECT * FROM pg_create_logical_replication_slot('outbox_slot', 'test_decoding');
