#!/usr/bin/env bash
# Show tablets of a YSQL table with their leader, and a per-node leader count.
#   scripts/tablets.sh payments
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
table="${1:?usage: tablets.sh TABLE}"
out=$(ybadmin list_tablets ysql.yugabyte "$table" 0)
echo "$out"
echo
echo "Leaders per node:"
echo "$out" | awk -F'\t' 'NR>1 {gsub(/ /,"",$3); print $3}' | sort | uniq -c
