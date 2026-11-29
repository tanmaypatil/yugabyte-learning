-- Post one payment and write its event in ONE transaction (the outbox pattern).
BEGIN;
UPDATE payments SET status = 'POSTED' WHERE payment_id = 42;
INSERT INTO outbox (aggregate_id, event_type, payload)
SELECT payment_id, 'PaymentPosted',
       jsonb_build_object('payment_id', payment_id, 'type', payment_type,
                          'debit_mop', debit_mop, 'credit_mop', credit_mop, 'amount_cents', amount_cents)
FROM payments WHERE payment_id = 42;
COMMIT;

-- A rolled-back transaction: its outbox row must NEVER reach the stream.
BEGIN;
UPDATE payments SET status = 'POSTED' WHERE payment_id = 43;
INSERT INTO outbox (aggregate_id, event_type, payload) VALUES (43, 'PaymentPosted', '{"note": "rolled back"}');
ROLLBACK;

-- A return arrives for payment 40 (a NACHA_RTN in the generated data).
BEGIN;
UPDATE payments SET status = 'RETURNED' WHERE payment_id = 40;
INSERT INTO outbox (aggregate_id, event_type, payload)
VALUES (40, 'PaymentReturned', '{"payment_id": 40, "return_code": "R01", "reason": "Insufficient funds"}');
COMMIT;
