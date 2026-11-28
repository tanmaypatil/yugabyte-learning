-- Experiment 2: a payments table that starts as ONE tablet, so you can watch it split.
DROP TABLE IF EXISTS payments;
CREATE TABLE payments (
  payment_id        bigint      NOT NULL,
  file_id           bigint      NOT NULL,     -- one NACHA file
  batch_number      int         NOT NULL,     -- batch header within the file
  trace_number      char(15)    NOT NULL,     -- ODFI routing (8) + sequence (7)
  transaction_code  smallint    NOT NULL,     -- 22 credit checking, 27 debit checking, ...
  receiving_dfi     char(9)     NOT NULL,
  dfi_account       varchar(17) NOT NULL,
  amount_cents      bigint      NOT NULL,
  individual_name   varchar(22) NOT NULL,
  sec_code          char(3)     NOT NULL DEFAULT 'PPD',
  status            varchar(12) NOT NULL DEFAULT 'RECEIVED',
  created_at        timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (payment_id HASH)
) SPLIT INTO 1 TABLETS;

SELECT num_tablets FROM yb_table_properties('payments'::regclass);
