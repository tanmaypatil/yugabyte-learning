#!/usr/bin/env bash
# Experiment 5 driver: compare per-payment clearing updates vs summary posting.
#   scripts/hot-row.sh [clients=16] [seconds=30]
#   scripts/hot-row.sh 4,8,16,32,64 30      # sweep: one A and one B run per client count
#
# Every run appends one row to a CSV (default results/hot-row.csv, override with CSV=path):
#   run_at,experiment,clients,seconds,tps,latency_ms,failed
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
client_list="${1:-16}"; secs="${2:-30}"
csv="${CSV:-results/hot-row.csv}"

mkdir -p "$(dirname "$csv")"
[ -s "$csv" ] || echo "run_at,experiment,clients,seconds,tps,latency_ms,failed" > "$csv"

bench() {  # bench <script> <label> <experiment A|B> <clients>
  local script="$1" label="$2" experiment="$3" clients="$4" out tps lat failed
  docker cp "sql/05/$script" yb-1:/tmp/"$script" >/dev/null
  echo "== $label: $clients clients, ${secs}s"
  # ysql_bench's -j (threads) can't exceed -c (clients).
  out=$(docker exec yb-1 postgres/bin/ysql_bench -h yb-1 -U yugabyte -n -c "$clients" \
    -j "$(( clients < 4 ? clients : 4 ))" -T "$secs" -r -f /tmp/"$script" yugabyte 2>&1 || true)
  grep -E 'tps =|latency average|number of (transactions actually processed|failed)|UPDATE accounts.*account_id = 0|^ +[0-9.]+ +[0-9]+ +[0-9]+ +(INSERT|UPDATE)' <<<"$out" || true

  tps=$(awk '/^tps = /{print $3; exit}' <<<"$out")
  lat=$(awk '/^latency average = /{print $4; exit}' <<<"$out")
  failed=$(awk '/^number of failed transactions:/{print $5; exit}' <<<"$out")
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ),$experiment,$clients,$secs,${tps:-},${lat:-},${failed:-0}" >> "$csv"
  echo
}

for clients in ${client_list//,/ }; do
  scripts/sql.sh sql/05-ledger-schema.sql >/dev/null
  bench per-payment.sql "A. per-payment clearing update (hot row)" A "$clients"

  scripts/sql.sh sql/05-ledger-schema.sql >/dev/null
  bench summary-entry.sql "B. customer side only, clearing deferred" B "$clients"
  echo "== B. summary posting"
  scripts/sql.sh sql/05-summary-post.sql
  echo
done

echo "== Results appended to $csv"
column -s, -t "$csv" 2>/dev/null || cat "$csv"
