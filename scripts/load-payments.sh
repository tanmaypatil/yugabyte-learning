#!/usr/bin/env bash
# Append N payments to the payments table in chunks of 100k (keeps each transaction small).
#   scripts/load-payments.sh 100
#   scripts/load-payments.sh 1000000
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
total="${1:?usage: load-payments.sh N}"; chunk=100000
start=$(ysql yb-1 -tAc 'select coalesce(max(payment_id),0) from payments')
done_rows=0; t0=$(date +%s)
while [ "$done_rows" -lt "$total" ]; do
  n=$(( total - done_rows < chunk ? total - done_rows : chunk ))
  ysql yb-1 -q -v ON_ERROR_STOP=1 -v start="$((start + done_rows))" -v n="$n" < sql/02-load.sql
  done_rows=$((done_rows + n))
  echo "  loaded $done_rows / $total  ($(( $(date +%s) - t0 ))s)"
done
ysql yb-1 -tAc "select 'rows=' || count(*) || '  tablets=' || (select num_tablets from yb_table_properties('payments'::regclass)) from payments"
