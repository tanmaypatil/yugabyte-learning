-- Experiment 7: geo-partitioning. Pin each partition's leaders (or all replicas) to a zone.
-- In this lab a "zone" stands in for an AWS region: lab.region1.zone1 ~ us-east-1, and so on.
DROP TABLE IF EXISTS payments_geo;
DROP TABLESPACE IF EXISTS home_zone1;
DROP TABLESPACE IF EXISTS home_zone2;
DROP TABLESPACE IF EXISTS only_zone3;

-- RF3 everywhere, but leaders prefer zone1, then zone2. Reads and writes are served from zone1.
CREATE TABLESPACE home_zone1 WITH (replica_placement='{"num_replicas":3,"placement_blocks":[
  {"cloud":"lab","region":"region1","zone":"zone1","min_num_replicas":1,"leader_preference":1},
  {"cloud":"lab","region":"region1","zone":"zone2","min_num_replicas":1,"leader_preference":2},
  {"cloud":"lab","region":"region1","zone":"zone3","min_num_replicas":1}]}');

-- Same, homed in zone2.
CREATE TABLESPACE home_zone2 WITH (replica_placement='{"num_replicas":3,"placement_blocks":[
  {"cloud":"lab","region":"region1","zone":"zone1","min_num_replicas":1},
  {"cloud":"lab","region":"region1","zone":"zone2","min_num_replicas":1,"leader_preference":1},
  {"cloud":"lab","region":"region1","zone":"zone3","min_num_replicas":1,"leader_preference":2}]}');

-- Data residency: ONE replica, only in zone3. Never leaves zone3, and doesn't survive losing it.
CREATE TABLESPACE only_zone3 WITH (replica_placement='{"num_replicas":1,"placement_blocks":[
  {"cloud":"lab","region":"region1","zone":"zone3","min_num_replicas":1}]}');

-- One logical table, partitioned by the originator's home region.
CREATE TABLE payments_geo (
  payment_id     bigint NOT NULL,
  home_zone      text   NOT NULL,     -- the originator's home region
  originator_id  bigint NOT NULL,
  payment_type   varchar(10) NOT NULL,
  amount_cents   bigint NOT NULL,
  PRIMARY KEY (payment_id HASH, home_zone)   -- partition key must be in the PK
) PARTITION BY LIST (home_zone);

CREATE TABLE payments_geo_z1 PARTITION OF payments_geo FOR VALUES IN ('zone1') TABLESPACE home_zone1 SPLIT INTO 3 TABLETS;
CREATE TABLE payments_geo_z2 PARTITION OF payments_geo FOR VALUES IN ('zone2') TABLESPACE home_zone2 SPLIT INTO 3 TABLETS;
CREATE TABLE payments_geo_z3 PARTITION OF payments_geo FOR VALUES IN ('zone3') TABLESPACE only_zone3 SPLIT INTO 3 TABLETS;

INSERT INTO payments_geo
SELECT g, 'zone' || (1 + g % 3), g % 10,
       CASE WHEN g % 20 = 0 THEN 'NACHA_RTN' WHEN g % 5 = 0 THEN 'NACHA_DD' ELSE 'NACHA_CT' END,
       (g * 37) % 500000 + 100
FROM generate_series(1, 30000) g;

-- The app sees one table; rows were routed to partitions by home_zone.
SELECT tableoid::regclass AS partition, count(*) FROM payments_geo GROUP BY 1 ORDER BY 1;
