\unset ECHO
SET client_min_messages = notice;
SET session timezone = 'UTC';

-- A pushed-down GROUP BY must be costed with the estimated number of groups,
-- not a fixed 1000 rows. Otherwise a costly local function over the grouped
-- result (think a per-group LLM call) makes the planner pull raw rows and
-- aggregate locally instead of pushing the aggregate down.

CREATE SERVER gac_svr FOREIGN DATA WRAPPER clickhouse_fdw
    OPTIONS(dbname 'gac_test', driver 'binary');
CREATE USER MAPPING FOR CURRENT_USER SERVER gac_svr;

CREATE SERVER gac_admin FOREIGN DATA WRAPPER clickhouse_fdw;
CREATE USER MAPPING FOR CURRENT_USER SERVER gac_admin;

CALL clickhouse_perform('gac_admin', 'DROP DATABASE IF EXISTS gac_test');
CALL clickhouse_perform('gac_admin', 'CREATE DATABASE gac_test');
CALL clickhouse_perform('gac_admin', $$
    CREATE TABLE gac_test.tickets (
        customer_id UInt32   NOT NULL,
        ticket_text String   NOT NULL,
        created_at  DateTime NOT NULL
    ) ENGINE = MergeTree ORDER BY customer_id;
$$);
CALL clickhouse_perform('gac_admin', $$
    INSERT INTO gac_test.tickets
    SELECT number % 5, concat('ticket ', toString(number)), now() - INTERVAL (number * 3) HOUR
    FROM numbers(100);
$$);

CREATE SCHEMA gac;
IMPORT FOREIGN SCHEMA gac_test FROM SERVER gac_svr INTO gac;

-- Stands in for an expensive per-row function: not inlinable, default COST 100.
CREATE FUNCTION gac_costly(t text) RETURNS text LANGUAGE plpgsql AS
$$ BEGIN RETURN 'len=' || length(t); END $$;

\echo -- grouped aggregate under a costly local function must be pushed down
EXPLAIN (COSTS OFF)
SELECT g.customer_id, gac_costly(g.texts)
FROM (SELECT customer_id, string_agg(ticket_text, ',') AS texts
      FROM gac.tickets
      WHERE created_at >= now() - interval '30 days'
      GROUP BY customer_id) AS g;

SELECT g.customer_id, gac_costly(g.texts)
FROM (SELECT customer_id, string_agg(ticket_text, ',') AS texts
      FROM gac.tickets
      WHERE created_at >= now() - interval '30 days'
      GROUP BY customer_id) AS g
ORDER BY g.customer_id;

\echo -- plain aggregate under a costly local function
EXPLAIN (COSTS OFF)
SELECT gac_costly(string_agg(ticket_text, ',')) FROM gac.tickets;

-- Clean up.
DROP FUNCTION gac_costly(text);
DROP SCHEMA gac CASCADE;
DROP USER MAPPING FOR CURRENT_USER SERVER gac_svr;
DROP SERVER gac_svr CASCADE;
DROP USER MAPPING FOR CURRENT_USER SERVER gac_admin;
DROP SERVER gac_admin CASCADE;
