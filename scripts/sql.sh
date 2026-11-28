#!/usr/bin/env bash
# Run a SQL file (or stdin) on a node.  scripts/sql.sh sql/02-payments.sql [yb-1]
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
file="${1:--}"; node="${2:-yb-1}"
if [ "$file" = "-" ]; then ysql "$node" -v ON_ERROR_STOP=1; else ysql "$node" -v ON_ERROR_STOP=1 < "$file"; fi
