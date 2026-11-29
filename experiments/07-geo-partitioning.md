# 7. Geo-partitioning: pin rows to a home region

**Goal:** split one logical `payments_geo` table into partitions by the originator's **home region**, and use tablespaces to control where each partition's leaders and replicas live. This is the building block for your phase-2 multi-region active-active design ("a home region per originator").

**Time:** 15 minutes. **Needs:** cluster up. Independent of the other experiments.

## The lab stand-in for regions

The 3 containers are `lab.region1.zone1`, `zone2` and `zone3` (see `--cloud_location` in `docker-compose.yml`). Treat each **zone as a region**: zone1 is `us-east-1`, zone2 is `us-west-2`, zone3 is `eu-west-1`. The mechanics are identical. Real regions just add 30 to 150 ms of latency between them.

## Run

```bash
scripts/sql.sh sql/07-geo.sql
```

It creates three tablespaces and one partitioned table:

| partition | rows where | tablespace | placement |
|---|---|---|---|
| `payments_geo_z1` | `home_zone = 'zone1'` | `home_zone1` | RF3, **leaders prefer zone1** |
| `payments_geo_z2` | `home_zone = 'zone2'` | `home_zone2` | RF3, **leaders prefer zone2** |
| `payments_geo_z3` | `home_zone = 'zone3'` | `only_zone3` | **RF1, only in zone3** (data residency) |

Then wait about 30 seconds for the load balancer to move leaders, and look:

```bash
for p in payments_geo_z1 payments_geo_z2 payments_geo_z3; do echo "== $p"; scripts/tablets.sh $p | tail -n +5; done
```

## What to look at

1. **Leaders follow the tablespace.** In the test run, right after creation, each partition's 3 leaders were spread 1/1/1. About 30 s later, all 3 `payments_geo_z1` leaders were on yb-1 and all 3 `payments_geo_z2` leaders were on yb-2. `leader_preference` is applied by the load balancer, not at creation.
2. **The app sees one table.** `SELECT ... FROM payments_geo` works as usual. The `home_zone` value routes each row to its partition (`tableoid::regclass` in the script's last query shows which).
3. **The partition key must be in the primary key:** `PRIMARY KEY (payment_id HASH, home_zone)`. That's a PostgreSQL partitioning rule, and it shapes your keys.
4. **`only_zone3` has 1 replica.** Its 3 tablets live only on yb-3: RF1, so zero copies elsewhere. That's data residency (for example, EU data must stay in the EU). Try `docker stop yb-3`, then `select count(*) from payments_geo_z3;`. It fails until yb-3 is back, while z1 and z2 keep working. That's the price of residency without replicas in other regions.
5. **Master UI → Tables → payments_geo_z1** (http://localhost:7010) shows the replicas and which one is LEADER.

## Questions to answer for yourself

- A query `WHERE payment_id = 42` without `home_zone`: how many partitions must it check? Add `home_zone` and compare with `EXPLAIN (ANALYZE, DIST)`.
- What happens to writes for zone1 originators if zone1 (yb-1) goes down? (Leaders move to the second preference, zone2. Writes keep working, with higher latency in real life.)

## NACHA mapping

Phase 2 active-active: each originator gets a home region, and its payments partition is led there. A file arriving in us-east-1 for a us-east-1 originator commits with in-region latency, and a region failure moves leadership to the next preference. **Out of syllabus:** YugabyteDB also supports *row-level* geo-partitioning on a 3-region cluster with `yb_server_region()` defaults, and *read replicas*. Look them up and decide which your design needs.
