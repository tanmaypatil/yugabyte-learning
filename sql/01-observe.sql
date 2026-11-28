-- Experiment 1: a small table to look at tablets, replicas and leaders.
DROP TABLE IF EXISTS originators;
CREATE TABLE originators (
  originator_id   bigint PRIMARY KEY,          -- HASH sharded by default (first PK column)
  company_name    text   NOT NULL,
  company_id      char(10) NOT NULL,           -- NACHA batch header "Company Identification"
  odfi_routing    char(9)  NOT NULL
) SPLIT INTO 3 TABLETS;

INSERT INTO originators
SELECT g, 'Originator ' || g, lpad(g::text, 10, '0'), '0110000' || lpad((g % 100)::text, 2, '0')
FROM generate_series(1, 100) g;

-- How many tablets, how is the key distributed, is it colocated?
SELECT * FROM yb_table_properties('originators'::regclass);

-- Which hash bucket (0..65535) does each key land in? Tablets own contiguous bucket ranges.
SELECT originator_id, yb_hash_code(originator_id) AS hash_code
FROM originators ORDER BY originator_id LIMIT 10;
