#!/usr/bin/env bash
# Experiment 5 driver: compare per-payment clearing updates vs summary posting.
#   scripts/hot-row.sh [clients=16] [seconds=30]
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
clients="${1:-16}"; secs="${2:-30}"

bench() {  # bench <script> <label>
  docker cp "sql/05/$1" yb-1:/tmp/"$1" >/dev/null
  echo "== $2: $clients clients, ${secs}s"
  docker exec yb-1 postgres/bin/ysql_bench -h yb-1 -U yugabyte -n -c "$clients" -j 4 -T "$secs" \
    -r -f /tmp/"$1" yugabyte 2>&1 \
    | grep -E 'tps =|latency average|number of (transactions actually processed|failed)|UPDATE accounts.*account_id = 0|^ +[0-9.]+ +[0-9]+ +[0-9]+ +(INSERT|UPDATE)' || true
  echo
}

scripts/sql.sh sql/05-ledger-schema.sql >/dev/null
bench per-payment.sql "A. per-payment clearing update (hot row)"

scripts/sql.sh sql/05-ledger-schema.sql >/dev/null
bench summary-entry.sql "B. customer side only, clearing deferred"
echo "== B. summary posting"
scripts/sql.sh sql/05-summary-post.sql
