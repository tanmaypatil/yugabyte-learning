#!/usr/bin/env bash
# Remove the lab: containers, network and all data. Nothing survives.
set -euo pipefail
cd "$(dirname "$0")/.."
docker compose --profile monitoring down -v --remove-orphans
docker rm -f yblab-loader >/dev/null 2>&1 || true
docker volume rm yblab-m2 >/dev/null 2>&1 || true   # Maven cache for the Java loader
echo "Lab removed. (Image kept; 'docker image rm \${YB_IMAGE}' frees ~2 GB.)"
