-- Experiment 6b: helper functions that generate synthetic rows for the 6b tables.
-- Each value is built from a row id and the column's position in its table. The Java loader
-- (SHAPE=wide|split|hybrid|typed) follows the same rules, so SQL and Java loads write the same data:
--   iat_ on 2% of rows, ret_ on 5%, noc_ on 1%, add_ on 25%, ext_attr_ on 30%; NULL otherwise.
--   varchar(n) is filled to about 2/3 of n, char(n) to n.
--   1 file = 100,000 payments, 1 batch = 1,000 payments.

CREATE OR REPLACE FUNCTION lab_fill_expr(tbl text, col text, typ text, len int, pos int) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    -- keys
    WHEN tbl = 'payment_file'  AND col = 'file_id'      THEN 'id'
    WHEN tbl = 'payment_batch' AND col = 'batch_id'     THEN 'id'
    WHEN tbl = 'payment_batch' AND col = 'file_id'      THEN '1 + (id - 1) / 100'
    WHEN tbl = 'payment_batch' AND col = 'batch_number' THEN '(1 + (id - 1) % 100)::int'
    WHEN col = 'payment_id' THEN 'id'
    WHEN col = 'file_id'    THEN '1 + (id - 1) / 100000'
    WHEN col = 'batch_id'   THEN '1 + (id - 1) / 1000'
    ELSE
      CASE WHEN col LIKE 'iat\_%'       THEN 'CASE WHEN id % 50 = 0 THEN '
           WHEN col LIKE 'ret\_%'       THEN 'CASE WHEN id % 20 = 0 THEN '
           WHEN col LIKE 'noc\_%'       THEN 'CASE WHEN id % 100 = 0 THEN '
           WHEN col LIKE 'add\_%'       THEN 'CASE WHEN id % 4 = 0 THEN '
           WHEN col LIKE 'ext\_attr\_%' THEN 'CASE WHEN id % 10 < 3 THEN '
           ELSE '' END
      || CASE typ
           WHEN 'smallint' THEN format('((id + %s) %% 100)::smallint', pos)
           WHEN 'integer'  THEN format('((id * %s) %% 100000)::int', pos)
           WHEN 'bigint'   THEN format('(id * %s) %% 1000000000', pos)
           WHEN 'numeric'  THEN format('((id * %s) %% 100000) / 100.0', pos)
           WHEN 'boolean'  THEN format('(id + %s) %% 2 = 0', pos)
           WHEN 'date'     THEN format('current_date + ((id + %s) %% 30)::int', pos)
           WHEN 'timestamp with time zone' THEN format('now() - make_interval(secs => (id + %s) %% 86400)', pos)
           WHEN 'character' THEN format('rpad(%L || id, %s, %L)', 'C' || pos || '-', len, 'ABCDEFGHIJKLMNOPQRSTUVWXYZ')
           ELSE                  format('rpad(%L || id, %s, %L)', 'V' || pos || '-', greatest(1, len * 2 / 3), 'abcdefghijklmnopqrstuvwxyz')
         END
      || CASE WHEN col ~ '^(iat|ret|noc|add|ext_attr)_' THEN ' END' ELSE '' END
  END
$$;

-- "<expr> AS col, ..." for every column of tbl, as a function of id.
CREATE OR REPLACE FUNCTION lab_select(tbl text) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT string_agg(lab_fill_expr(tbl, column_name, data_type, character_maximum_length, ordinal_position::int)
                    || ' AS ' || quote_ident(column_name), ', ' ORDER BY ordinal_position)
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = tbl
$$;

-- Insert the file and batch header rows that payments first_id..last_id belong to (once each).
CREATE OR REPLACE FUNCTION lab_load_headers(first_id bigint, last_id bigint) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE format('INSERT INTO payment_file SELECT %s FROM generate_series(%s::bigint, %s) id ON CONFLICT DO NOTHING',
                 lab_select('payment_file'), 1 + (first_id - 1) / 100000, 1 + (last_id - 1) / 100000);
  EXECUTE format('INSERT INTO payment_batch SELECT %s FROM generate_series(%s::bigint, %s) id ON CONFLICT DO NOTHING',
                 lab_select('payment_batch'), 1 + (first_id - 1) / 1000, 1 + (last_id - 1) / 1000);
END $$;

-- Comma-separated quoted column list of a table, minus the given columns.
CREATE OR REPLACE FUNCTION lab_cols(tbl text, skip text[] DEFAULT '{}') RETURNS text LANGUAGE sql STABLE AS $$
  SELECT string_agg(quote_ident(column_name), ', ' ORDER BY ordinal_position)
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = tbl AND column_name <> ALL (skip)
$$;

-- Load payments start+1 .. start+n in one shape:
--   'wide'   payments_wide
--   'split'  payments_core + payments_detail (every non-core column in JSONB)
--   'hybrid' payments_hybrid (dense columns + sparse JSONB)
--   'typed'  payments_tcore + payments_tdetail (like split, but every detail field a typed column)
CREATE OR REPLACE FUNCTION lab_load(shape text, start bigint, n bigint) RETURNS void LANGUAGE plpgsql AS $$
DECLARE core text; dense text; det text; gen text;
BEGIN
  PERFORM lab_load_headers(start + 1, start + n);
  gen := format('SELECT %s FROM generate_series(%s::bigint + 1, %s::bigint + %s) id', lab_select('payments_wide'), start, start, n);
  IF shape = 'wide' THEN
    EXECUTE 'INSERT INTO payments_wide ' || gen;
  ELSIF shape = 'split' THEN
    core := lab_cols('payments_core');
    EXECUTE format('WITH w AS (%s), c AS (INSERT INTO payments_core (%s) SELECT %s FROM w)
                    INSERT INTO payments_detail
                    SELECT payment_id, jsonb_strip_nulls(to_jsonb(w) - %L::text[]) FROM w',
                   gen, core, core, string_to_array(replace(core, '"', ''), ', '));
  ELSIF shape = 'hybrid' THEN
    dense := lab_cols('payments_hybrid', '{sparse}');
    EXECUTE format('WITH w AS (%s)
                    INSERT INTO payments_hybrid (%s, sparse)
                    SELECT %s, jsonb_strip_nulls(to_jsonb(w) - %L::text[]) FROM w',
                   gen, dense, dense, string_to_array(replace(dense, '"', ''), ', '));
  ELSIF shape = 'typed' THEN
    core := lab_cols('payments_tcore');
    det  := lab_cols('payments_tdetail');
    EXECUTE format('WITH w AS (%s), c AS (INSERT INTO payments_tcore (%s) SELECT %s FROM w)
                    INSERT INTO payments_tdetail (%s) SELECT %s FROM w',
                   gen, core, core, det, det);
  ELSE
    RAISE EXCEPTION 'shape must be wide, split, hybrid or typed, got %', shape;
  END IF;
END $$;
