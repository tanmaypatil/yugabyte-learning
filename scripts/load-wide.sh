#!/usr/bin/env bash
# Experiment 6b: server-side load of N payments in one shape, in chunks of 20k.
#   scripts/load-wide.sh wide 200000     # payments_wide
#   scripts/load-wide.sh split 200000    # payments_core + payments_detail (all non-core in JSONB)
#   scripts/load-wide.sh hybrid 200000   # payments_hybrid (dense columns + sparse JSONB)
#   scripts/load-wide.sh typed 200000    # payments_tcore + payments_tdetail (no JSONB)
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
shape="${1:?usage: load-wide.sh wide|split|hybrid|typed N}"; total="${2:?usage: load-wide.sh wide|split|hybrid|typed N}"; chunk=20000
case "$shape" in wide) table=payments_wide ;; split) table=payments_core ;; typed) table=payments_tcore ;; *) table=payments_$shape ;; esac
start=$(ysql yb-1 -tAc "select coalesce(max(payment_id),0) from $table")
done_rows=0; t0=$(date +%s.%N)
while [ "$done_rows" -lt "$total" ]; do
  n=$(( total - done_rows < chunk ? total - done_rows : chunk ))
  ysql yb-1 -qtA -v ON_ERROR_STOP=1 -c "select lab_load('$shape', $((start + done_rows)), $n)" >/dev/null
  done_rows=$((done_rows + n))
  echo "  $shape: loaded $done_rows / $total"
done
awk -v n="$total" -v t0="$t0" -v t1="$(date +%s.%N)" -v s="$shape" \
  'BEGIN { printf "Done: %s %d rows in %.1fs = %.0f rows/s\n", s, n, t1 - t0, n / (t1 - t0) }'
