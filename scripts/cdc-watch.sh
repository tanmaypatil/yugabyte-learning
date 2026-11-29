#!/usr/bin/env bash
# Stream changes from the outbox_slot replication slot to your terminal (Ctrl-C to stop).
# The slot keeps its position: stop and restart, and you continue where you left off.
set -euo pipefail
exec docker exec -it yb-1 postgres/bin/pg_recvlogical -h yb-1 -U yugabyte -d yugabyte \
  --slot outbox_slot --start -o include-xids=0 -f -
