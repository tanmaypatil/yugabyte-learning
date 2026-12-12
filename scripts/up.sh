#!/usr/bin/env bash
# Start the 3-node RF3 lab cluster and wait until it is ready.
#   scripts/up.sh                 # cluster only
#   scripts/up.sh --monitoring    # plus Prometheus, Grafana and a container-stats exporter (experiment 11)
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
[ -f .env ] && set -a && source .env && set +a

profile=()
[ "${1:-}" = "--monitoring" ] && profile=(--profile monitoring)
docker compose ${profile[@]+"${profile[@]}"} up -d   # (macOS bash 3.2-safe empty array)

echo "Waiting for 3 voting masters and 3 ALIVE tablet servers..."
ready=0
for i in $(seq 1 90); do
  masters=$(ybadmin list_all_masters 2>/dev/null | grep -cE 'ALIVE +\s*(LEADER|FOLLOWER)' || true)
  tservers=$(ybadmin list_all_tablet_servers 2>/dev/null | grep -c ALIVE || true)
  if [ "$masters" -ge 3 ] && [ "$tservers" -ge 3 ]; then ready=1; break; fi
  sleep 2
done
[ "$ready" = 1 ] || { echo "Not ready: masters=$masters tservers=$tservers. Check: docker compose logs"; exit 1; }

for n in yb-1 yb-2 yb-3; do
  for i in $(seq 1 60); do ysql "$n" -c 'select 1' >/dev/null 2>&1 && break; sleep 2; done
done

# Pin RF3, one replica per zone (idempotent).
docker exec yb-1 bin/yugabyted configure data_placement --fault_tolerance=zone --rf=3 >/dev/null

echo
ybadmin list_all_masters | awk 'NR>1 {print $2, $3, $4}'
echo
ybadmin list_all_tablet_servers | awk 'NR>1 {print $2, $4}'
cat <<MSG

Cluster is up (RF3, one replica per zone).
  Master UI      http://localhost:${YB1_MASTER_UI_PORT:-7010}
  TServer UI     http://localhost:9000   (yb-2: 9001, yb-3: 9002)
  yugabyted UI   http://localhost:15433
  YSQL           localhost:5433 / 5434 / 5435   user=yugabyte db=yugabyte, no password
  Shell          docker exec -it yb-1 bin/ysqlsh -h yb-1

Tear down when done:  scripts/teardown.sh
MSG
if [ -n "${profile[*]+x}" ]; then cat <<MSG

Monitoring (experiment 11):
  Grafana        http://localhost:3000   (dashboard "YugabyteDB lab", no login)
  Prometheus     http://localhost:9090
MSG
fi
