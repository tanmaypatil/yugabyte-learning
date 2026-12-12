#!/usr/bin/env bash
# Experiment 6b: (re)create payment_file, payment_batch, payments_wide, payments_core,
# payments_detail, payments_hybrid, payments_tcore, payments_tdetail and the row-generator functions. Drops any existing 6b data.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
ysql yb-1 -q -v ON_ERROR_STOP=1 < sql/06b-wide-schema.sql 2>&1 | grep -v NOTICE || true
ysql yb-1 -q -v ON_ERROR_STOP=1 < sql/06b-functions.sql
ysql yb-1 -tA -F' ' -c "
  select rpad(c.relname, 16), count(a.attnum) || ' columns'
  from pg_class c join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
  where c.relname in ('payment_file','payment_batch','payments_wide','payments_core','payments_detail','payments_hybrid','payments_tcore','payments_tdetail')
  group by c.relname order by 2 desc"
