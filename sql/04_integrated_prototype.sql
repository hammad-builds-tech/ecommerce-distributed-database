/* =====================================================================
   ADBMS CCP  -  File 04: Integrated prototype (simulation)
   Covers: Task 4  - branch data access, order processing, consistency,
                     access restriction, replication and node failure
   Run on: database ecommerce_ccp, after files 01-03.
   Demo  : run one STEP at a time (select it, press F5).
   ===================================================================== */

-- STEP 1: Local data access - a region query only touches its own node.
-- Look for "south_node.orders" in the plan: north_node is never scanned
-- (partition pruning = the query is routed to the right site).
EXPLAIN (ANALYZE, VERBOSE, COSTS OFF)
SELECT COUNT(*), SUM(total_amount) FROM central.orders WHERE region = 'SOUTH';

-- STEP 2: Karachi staff checks stock at their own branch
SET ROLE staff_karachi;
SELECT b.branch_name, p.product_name, i.qty_on_hand
FROM central.inventory i
JOIN central.branches b ON b.branch_id = i.branch_id
JOIN central.products p ON p.product_id = i.product_id
WHERE i.branch_id = 2 AND i.product_id BETWEEN 11 AND 15
ORDER BY p.product_id;
RESET ROLE;

-- STEP 3: Karachi staff sells 2 units of product 12 at Karachi Clifton (safe procedure)
SET ROLE staff_karachi;
CALL central.place_order(40, 2, 12, 1, 'EASYPAISA');
CALL central.place_order(41, 2, 12, 1, 'CARD');
RESET ROLE;

-- STEP 4: Consistency check - stock went down by exactly the units sold,
-- and every new order has its line and its payment
SELECT o.order_id, o.customer_id, o.total_amount,
       oi.quantity, p.amount AS paid, p.method
FROM central.orders o
JOIN central.order_items oi ON oi.region = o.region AND oi.order_id = o.order_id
JOIN central.payments   p  ON p.region  = o.region AND p.order_id  = o.order_id
WHERE o.branch_id = 2 AND oi.product_id = 12 AND o.order_date::date = current_date;

SELECT qty_on_hand FROM central.inventory WHERE branch_id = 2 AND product_id = 12;

-- STEP 5: Access restriction - Lahore staff cannot see Karachi's new orders
SET ROLE staff_lahore;
SELECT COUNT(*) AS karachi_orders_visible_to_lahore
FROM central.orders WHERE branch_id = 2;          -- returns 0
RESET ROLE;

-- STEP 6: Replication - Head Office changes a price, regional copy is stale
UPDATE central.products SET unit_price = unit_price + 1000 WHERE product_id = 12;
SELECT 'central'  AS node, unit_price FROM central.products         WHERE product_id = 12
UNION ALL
SELECT 'south copy (stale)', unit_price FROM south_node.products_replica WHERE product_id = 12;

-- synchronise the replicas (in production: scheduled job or logical replication)
REFRESH MATERIALIZED VIEW south_node.products_replica;
REFRESH MATERIALIZED VIEW north_node.products_replica;
SELECT 'central'  AS node, unit_price FROM central.products         WHERE product_id = 12
UNION ALL
SELECT 'south copy (synced)', unit_price FROM south_node.products_replica WHERE product_id = 12;

-- STEP 7: Node failure - the NORTH node / network link goes down
UPDATE central.node_status SET is_online = false WHERE region = 'NORTH';

-- 7a. The SOUTH node keeps working: Karachi can still sell
CALL central.place_order(42, 1, 20, 1, 'COD');

-- 7b. A Lahore order is rejected cleanly, nothing half-done is saved
--     ERROR: Order rejected: NORTH node is offline, please retry later
CALL central.place_order(43, 4, 20, 1, 'COD');

-- 7c. Head Office report shows only the regions that are reachable
SELECT o.region, COUNT(*) AS orders, SUM(o.total_amount) AS revenue
FROM central.orders o
JOIN central.node_status n ON n.region = o.region AND n.is_online
GROUP BY o.region;

-- STEP 8: Node recovery - NORTH is back, all regions visible again
UPDATE central.node_status SET is_online = true WHERE region = 'NORTH';
CALL central.place_order(43, 4, 20, 1, 'COD');      -- the retry now succeeds
SELECT o.region, COUNT(*) AS orders, SUM(o.total_amount) AS revenue
FROM central.orders o
JOIN central.node_status n ON n.region = o.region AND n.is_online
GROUP BY o.region;

/* LIMITATIONS of this simulation (explained in the report)
   - All "nodes" are schemas in ONE PostgreSQL server, so there is no real
     network delay, bandwidth limit or independent crash.
   - Real deployment: each node is its own server; HQ reaches the fragments
     through postgres_fdw foreign tables and copies the catalogue with
     logical replication (PUBLICATION / SUBSCRIPTION).
   - A transaction that touched two real servers would need two-phase commit
     (PREPARE TRANSACTION); here one server gives ACID for free.
   - Node failure is simulated with the central.node_status flag, not a
     real crash; a real outage would surface as a connection timeout.               */
