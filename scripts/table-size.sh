#!/usr/bin/env bash
# Size of tables, per row:
#   disk/row:    SST bytes of one replica (on yb-1), after flush + full compaction. Compressed.
#                With RF3, the cluster stores 3x this. Compaction also drops data shared with a
#                parent tablet after a split, which would otherwise be counted twice.
#   logical/row: avg pg_column_size(row), the uncompressed row as PostgreSQL sees it.
#   scripts/table-size.sh payments_wide payments_core payments_detail
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
printf "%-18s %10s %12s %10s %12s\n" table rows sst_bytes disk/row logical/row
for t in "$@"; do
  ybadmin flush_table ysql.yugabyte "$t" >/dev/null
  ybadmin compact_table ysql.yugabyte "$t" 600 >/dev/null
done
sleep 3
for t in "$@"; do
  id=$(ybadmin list_tables include_table_id | awk -v t="yugabyte.$t" '$1 == t { print $NF }')
  rows=$(ysql yb-1 -tAc "select count(*) from $t")
  bytes=$(docker exec yb-1 bash -c "find /root/var/data/yb-data/tserver/data/rocksdb/table-$id -name '*.sst*' -printf '%s\n' | awk '{ s += \$1 } END { print s + 0 }'")
  logical=$(ysql yb-1 -tAc "select coalesce(avg(pg_column_size(x.*)), 0)::int from $t x")
  printf "%-18s %10d %12d %10.0f %12d\n" "$t" "$rows" "$bytes" "$(awk -v b="$bytes" -v r="$rows" 'BEGIN { print (r ? b / r : 0) }')" "$logical"
done
