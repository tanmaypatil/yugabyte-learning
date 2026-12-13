# YugabyteDB learning lab

A local 3-node YugabyteDB cluster (RF3) in Docker, plus guided experiments that answer the questions a payments pipeline needs answered before it goes distributed: where does my data live, what happens when it grows, what happens when a node dies, what does a query really cost, and where are the hot spots.

The companion project is a Java NACHA (ACH) file-processing pipeline, kept in a separate repo. The experiments use NACHA-shaped data: files, batches, entry details with trace numbers, and a settlement clearing account.

Everything is disposable. `scripts/up.sh` builds the cluster in about a minute and `scripts/teardown.sh` deletes all of it.

## Requirements

- Docker Desktop (or OrbStack / Colima) with **at least 6 GB of memory** for Docker. On a 16 GB MacBook Air, 8 GB is comfortable. Apple Silicon and Intel both work (the image is multi-arch).
- ~3 GB disk for the image.
- Ports 5433 to 5435, 7001, 7002, 7010, 9000 to 9002 and 15433 free.

On an 8 GB Mac, set `YB_MEM_LIMIT=1500m` in `.env` (copy `.env.example`) and close other apps.

**zsh (the macOS default shell):** the guides' commands have `# comments` at the end of some lines. zsh rejects those when you paste them (`parse error near '#'`) unless you turn comments on once: `echo 'setopt interactivecomments' >> ~/.zshrc && source ~/.zshrc`.

## Quick start

```bash
git clone https://github.com/tanmaypatil/yugabyte-learning.git
cd yugabyte-learning
scripts/up.sh                         # 3 nodes, RF3, waits until ready
docker exec -it yb-1 bin/ysqlsh -h yb-1
# ... experiments ...
scripts/teardown.sh                   # removes containers, network, data
```

| What | Where |
|---|---|
| Master UI (tables, tablets, tservers) | http://localhost:7010 (yb-2 on 7001, yb-3 on 7002) |
| TServer UI (yb-1; yb-2 on 9001, yb-3 on 9002) | http://localhost:9000 |
| yugabyted UI | http://localhost:15433 |
| YSQL (PostgreSQL wire) | `localhost:5433` (yb-1), `5434` (yb-2), `5435` (yb-3), user `yugabyte`, db `yugabyte`, no password |

## Experiments

Do them in order. Each guide says what to run, what to look at, and how it maps to the NACHA pipeline.

| # | Guide | You learn |
|---|---|---|
| 1 | [Tablets and leaders](experiments/01-tablets-and-leaders.md) | Hash sharding, tablets, Raft leaders, the master UI, `yb-admin list_tablets`, `yb_table_properties` |
| 2 | [Auto tablet splitting](experiments/02-auto-tablet-splitting.md) | A 1-tablet `payments` table growing to 12 tablets under 1M rows |
| 3 | [Node failure](experiments/03-node-failure.md) | Leader failover, the stall it causes, majority loss |
| 4 | [EXPLAIN (ANALYZE, DIST)](experiments/04-explain-analyze-dist.md) | Storage RPCs per plan, hash vs range, covering indexes |
| 5 | [Hot-row contention](experiments/05-hot-row-contention.md) | Clearing-account updates per payment (~30 TPS) vs summary posting (~400 TPS) |
| 6 | [Java smart-driver loader](experiments/06-java-smart-driver-loader.md) (optional) | `jdbc-yugabytedb` load balancing, batching, retries |
| 6b | [Wide payments](experiments/06b-wide-payments.md) | A real ~250-column payment: header tables, four shapes (wide, core + JSONB, hybrid, core + typed detail), load speed, bytes per row, query costs |
| 7 | [Geo-partitioning](experiments/07-geo-partitioning.md) | Tablespaces, leader preference, data residency, home region per originator |
| 8 | [Colocated tables](experiments/08-colocation.md) | Many small reference tables in one tablet |
| 9 | [Outbox + CDC](experiments/09-cdc-outbox.md) | Transactional outbox, logical replication slots, replay |
| 10 | [Backup and PITR](experiments/10-backup-pitr.md) | Snapshot schedules, restore to a timestamp, `ysql_dump` |
| 11 | [Observability](experiments/11-observability.md) | Prometheus + Grafana: DB, storage, cluster, container and app metrics on one timeline; a node kill watched live |

**After the experiments:** read [YugabyteDB vs PostgreSQL](docs/yugabyte-vs-postgres.md). It covers every difference the lab shows, rules of thumb, and assignments.

Numbers in the guides come from a test run on a 4 vCPU Linux box. Yours will differ; the shape should not.

## Layout

```
docker-compose.yml      3 yugabyted nodes, one per zone, lab flags (lowered split thresholds)
.env.example            image tag, per-node memory limit, per-process memory budget
scripts/
  up.sh / teardown.sh   create / destroy the cluster
  env.sh                `source` it for the ysql and ybadmin helpers
  sql.sh                run a SQL file on a node
  tablets.sh            tablets + leader of each + leaders per node
  load-payments.sh      server-side bulk load of N payments
  hot-row.sh            experiment 5 benchmark (ysql_bench)
  create-payments.sh    (re)create payments with N tablets
  cdc-watch.sh          experiment 9 change stream viewer
  run-loader.sh         experiment 6 Java loader, run inside the Docker network (SHAPE= for 6b)
  create-wide.sh        experiment 6b tables and row generators
  load-wide.sh          experiment 6b server-side load of one shape
  table-size.sh         bytes per row on disk and logical, per table
monitoring/             experiment 11: Prometheus config, Grafana dashboard, container-stats exporter
sql/                    SQL used by the experiments
experiments/            the guides
java-loader/            Maven project for experiment 6
```

## Helpers

```bash
source scripts/env.sh
ysql yb-2 -c 'select * from yb_servers()'     # ysqlsh on a given node
ybadmin list_all_masters                       # yb-admin against all 3 masters
ybadmin list_tablets ysql.yugabyte payments 0
```

## Lab settings that differ from production

Set in `docker-compose.yml` so the experiments show something at laptop scale:

- Tablet split thresholds lowered from 512 MB / 10 GB to 4 MB / 16 MB, and `memstore_size_mb=8`. See experiment 2.
- `yb_enable_read_committed_isolation=true` so Read Committed behaves like PostgreSQL's default.
- No authentication or TLS. The cluster only listens on your machine. Don't expose these ports.

The image is pinned (`yugabytedb/yugabyte:2025.2.9.1-b3`). Change `YB_IMAGE` in `.env` to try another release.

## Troubleshooting

- **`up.sh` says not ready**: `docker compose logs yb-2` (or `yb-3`). Usually Docker is short on memory. Raise Docker Desktop's limit or lower `YB_MEM_LIMIT`.
- **Why 7010 and not 7000?** YugabyteDB's master UI listens on 7000 inside the container, but macOS AirPlay Receiver owns port 7000 on the Mac, so yb-1's UI is published on 7010. Change it with `YB1_MASTER_UI_PORT` in `.env`.
- **Other port in use**: `lsof -nP -iTCP:<port> -sTCP:LISTEN` shows who has it. Stop it, or change the host side of the port in `docker-compose.yml`.
- **Start over**: `scripts/teardown.sh && scripts/up.sh`.
