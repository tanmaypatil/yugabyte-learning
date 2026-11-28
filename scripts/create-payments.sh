#!/usr/bin/env bash
# (Re)create the payments table with N tablets at creation time.
#   scripts/create-payments.sh       # 1 tablet: watch auto-splitting (experiment 2)
#   scripts/create-payments.sh 12    # pre-split: 12 tablets (4 per node) from the first row
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
tablets="${1:-1}"
ysql yb-1 -q -v ON_ERROR_STOP=1 -v tablets="$tablets" < sql/02-payments-schema.sql >/dev/null
echo "payments recreated with $tablets tablet(s)."
scripts/tablets.sh payments | tail -n +$(( tablets + 3 ))
