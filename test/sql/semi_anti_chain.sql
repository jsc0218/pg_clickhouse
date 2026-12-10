\unset ECHO
SET client_min_messages = notice;
SET session timezone = 'UTC';

-- EXISTS followed by NOT EXISTS over a join (the TPC-H Q21 shape) used to stop
-- at the first semi/anti join: the rest ran in Postgres and the big table was
-- read in full. The whole chain is now one remote query.

CREATE SERVER sac_svr FOREIGN DATA WRAPPER clickhouse_fdw
    OPTIONS(dbname 'sac_test', driver 'binary');
CREATE USER MAPPING FOR CURRENT_USER SERVER sac_svr;

CREATE SERVER sac_admin FOREIGN DATA WRAPPER clickhouse_fdw;
CREATE USER MAPPING FOR CURRENT_USER SERVER sac_admin;

CALL clickhouse_perform('sac_admin', 'DROP DATABASE IF EXISTS sac_test');
CALL clickhouse_perform('sac_admin', 'CREATE DATABASE sac_test');
CALL clickhouse_perform('sac_admin', $$
    CREATE TABLE sac_test.orders (
        o_key UInt32 NOT NULL,
        o_status String NOT NULL
    ) ENGINE = MergeTree ORDER BY o_key;
$$);
CALL clickhouse_perform('sac_admin', $$
    CREATE TABLE sac_test.lines (
        l_key  UInt32 NOT NULL,
        l_supp UInt32 NOT NULL,
        l_late UInt8  NOT NULL
    ) ENGINE = MergeTree ORDER BY (l_key, l_supp);
$$);
CALL clickhouse_perform('sac_admin', $$
    INSERT INTO sac_test.orders VALUES (1,'F'), (2,'F'), (3,'F'), (4,'O'), (5,'F');
$$);
-- (key, supplier, late): a late line is "waiting"
CALL clickhouse_perform('sac_admin', $$
    INSERT INTO sac_test.lines VALUES
        (1, 10, 1), (1, 20, 0),          -- late supplier 10, supplier 20 on time
        (2, 10, 1), (2, 20, 1),          -- two late suppliers: not the only one
        (3, 10, 1),                      -- one supplier only
        (4, 10, 1), (4, 20, 0),          -- order not finished
        (5, 10, 1), (5, 30, 0), (5, 40, 0);
$$);

CREATE SCHEMA sac;
IMPORT FOREIGN SCHEMA sac_test FROM SERVER sac_svr INTO sac;

\echo -- the join, the EXISTS and the NOT EXISTS are one remote query
EXPLAIN (COSTS OFF)
SELECT l1.l_supp, count(*) AS numwait
FROM sac.lines l1, sac.orders o
WHERE o.o_key = l1.l_key AND o.o_status = 'F' AND l1.l_late = 1
  AND EXISTS (SELECT 1 FROM sac.lines l2
              WHERE l2.l_key = l1.l_key AND l2.l_supp <> l1.l_supp)
  AND NOT EXISTS (SELECT 1 FROM sac.lines l3
                  WHERE l3.l_key = l1.l_key AND l3.l_supp <> l1.l_supp AND l3.l_late = 1)
GROUP BY l1.l_supp ORDER BY numwait DESC, l1.l_supp;

\echo -- supplier 10 is the only late one on orders 1 and 5
SELECT l1.l_supp, count(*) AS numwait
FROM sac.lines l1, sac.orders o
WHERE o.o_key = l1.l_key AND o.o_status = 'F' AND l1.l_late = 1
  AND EXISTS (SELECT 1 FROM sac.lines l2
              WHERE l2.l_key = l1.l_key AND l2.l_supp <> l1.l_supp)
  AND NOT EXISTS (SELECT 1 FROM sac.lines l3
                  WHERE l3.l_key = l1.l_key AND l3.l_supp <> l1.l_supp AND l3.l_late = 1)
GROUP BY l1.l_supp ORDER BY numwait DESC, l1.l_supp;

-- Clean up.
DROP SCHEMA sac CASCADE;
DROP USER MAPPING FOR CURRENT_USER SERVER sac_svr;
DROP SERVER sac_svr CASCADE;
DROP USER MAPPING FOR CURRENT_USER SERVER sac_admin;
DROP SERVER sac_admin CASCADE;
