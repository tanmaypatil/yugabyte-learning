-- Experiment 2: a payments table that starts as ONE tablet, so you can watch it split.
--
-- payment_type: NACHA_CT  credit transfer. Our customer pays out: debit their account (BOOK),
--                         credit goes out in a NACHA file.
--               NACHA_DD  direct debit. Our customer collects: debit arrives in a NACHA file,
--                         credit their account (BOOK).
--               NACHA_RTN return of an earlier credit: money comes back in a NACHA file,
--                         credit the customer (BOOK).
-- debit_mop / credit_mop: method of payment for each leg. BOOK = internal ledger posting,
--                         NACHA = moves through the ACH network (Fed/EPN) in a NACHA file.
-- Tablet count at creation: psql variable :tablets, default 1 (watch auto-splitting).
-- Pre-split instead with:  scripts/create-payments.sh 12
\if :{?tablets}
\else
  \set tablets 1
\endif

DROP TABLE IF EXISTS payments;
CREATE TABLE payments (
  payment_id        bigint      NOT NULL,
  payment_type      varchar(10) NOT NULL CHECK (payment_type IN ('NACHA_CT', 'NACHA_DD', 'NACHA_RTN')),
  debit_mop         varchar(5)  NOT NULL CHECK (debit_mop  IN ('NACHA', 'BOOK')),
  credit_mop        varchar(5)  NOT NULL CHECK (credit_mop IN ('NACHA', 'BOOK')),
  file_id           bigint      NOT NULL,     -- one NACHA file
  batch_number      int         NOT NULL,     -- batch header within the file
  trace_number      char(15)    NOT NULL,     -- ODFI routing (8) + sequence (7)
  transaction_code  smallint    NOT NULL,     -- 22 credit checking, 27 debit checking, 21 return of a credit, ...
  receiving_dfi     char(9)     NOT NULL,
  dfi_account       varchar(17) NOT NULL,
  amount_cents      bigint      NOT NULL,
  individual_name   varchar(22) NOT NULL,
  sec_code          char(3)     NOT NULL DEFAULT 'PPD',
  status            varchar(12) NOT NULL DEFAULT 'RECEIVED',
  created_at        timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (payment_id HASH)
) SPLIT INTO :tablets TABLETS;

SELECT num_tablets FROM yb_table_properties('payments'::regclass);
