#!/usr/bin/env bash
# Build and run the Java smart-driver loader inside the lab's Docker network,
# so the driver can reach yb-1/yb-2/yb-3 by the hostnames the cluster advertises.
#   ROWS=1000000 THREADS=8 BATCH=1000 scripts/run-loader.sh
#   SHAPE=wide ROWS=200000 scripts/run-loader.sh     # experiment 6b: SHAPE=narrow|wide|split|hybrid|typed
set -euo pipefail
cd "$(dirname "$0")/.."
docker volume create yblab-m2 >/dev/null
docker run --rm --name yblab-loader --network yblab-net \
  -v "$PWD/java-loader":/src -v yblab-m2:/root/.m2 -w /src \
  -e ROWS="${ROWS:-1000000}" -e THREADS="${THREADS:-8}" -e BATCH="${BATCH:-1000}" -e SHAPE="${SHAPE:-narrow}" \
  -e METRICS_PORT="${METRICS_PORT:-9464}" -e METRICS_LINGER="${METRICS_LINGER:-10}" \
  maven:3.9-eclipse-temurin-21 \
  bash -c 'mvn -q -B package -DskipTests && java -jar target/loader.jar'
