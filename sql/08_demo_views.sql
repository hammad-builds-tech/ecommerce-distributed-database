/* =====================================================================
   ADBMS CCP  -  File 08: Demo views (key outputs visible in pgAdmin)
   Run on: database ecommerce_ccp, after files 01-04, 06 and 07.

   Every key output of the project is saved here as a VIEW in schema
   ccp_outputs, so it shows in the pgAdmin tree:
     ecommerce_ccp > Schemas > ccp_outputs > Views
   Right-click a view > View/Edit Data > All Rows to see the result.
   The view queries are the same as the queries in the task files.

   NOTE: re-run this file after a reset. File 01 drops the schemas with
   CASCADE, which also drops these views.
   ===================================================================== */

DROP SCHEMA IF EXISTS ccp_outputs CASCADE;
CREATE SCHEMA ccp_outputs;

-- ---------------------------------------------------------------------
-- Task 1 (file 01): where does each row live?
-- ---------------------------------------------------------------------
CREATE VIEW ccp_outputs.t1_row_counts_per_node AS
SELECT 'branches' AS table_name, 'central (shared)' AS stored_in, COUNT(*) AS row_count FROM central.branches
UNION ALL SELECT 'customers',   'central (shared)',     COUNT(*) FROM central.customers
UNION ALL SELECT 'products',    'central (master)',     COUNT(*) FROM central.products
UNION ALL SELECT 'products_replica', 'south_node (copy)', COUNT(*) FROM south_node.products_replica
UNION ALL SELECT 'products_replica', 'north_node (copy)', COUNT(*) FROM north_node.products_replica
UNION ALL SELECT 'inventory',   'south_node fragment',  COUNT(*) FROM south_node.inventory
UNION ALL SELECT 'inventory',   'north_node fragment',  COUNT(*) FROM north_node.inventory
UNION ALL SELECT 'orders',      'south_node fragment',  COUNT(*) FROM south_node.orders
UNION ALL SELECT 'orders',      'north_node fragment',  COUNT(*) FROM north_node.orders
UNION ALL SELECT 'order_items', 'south_node fragment',  COUNT(*) FROM south_node.order_items
UNION ALL SELECT 'order_items', 'north_node fragment',  COUNT(*) FROM north_node.order_items
UNION ALL SELECT 'payments',    'south_node fragment',  COUNT(*) FROM south_node.payments
UNION ALL SELECT 'payments',    'north_node fragment',  COUNT(*) FROM north_node.payments;

-- ---------------------------------------------------------------------
-- Task 3 (file 03): who can do what
-- ---------------------------------------------------------------------
CREATE VIEW ccp_outputs.t3_privileges_summary AS
SELECT grantee, table_schema || '.' || table_name AS object, string_agg(DISTINCT privilege_type, ', ') AS privileges
FROM information_schema.role_table_grants
WHERE grantee IN ('branch_staff','management')
GROUP BY grantee, object ORDER BY grantee, object;

-- ---------------------------------------------------------------------
-- Task 4 (file 04, STEP 7c): Head Office report, only online regions
-- ---------------------------------------------------------------------
CREATE VIEW ccp_outputs.t4_orders_per_region_online AS
SELECT o.region, COUNT(*) AS orders, SUM(o.total_amount) AS revenue
FROM central.orders o
JOIN central.node_status n ON n.region = o.region AND n.is_online
GROUP BY o.region;

-- ---------------------------------------------------------------------
-- Task 6 (file 06): ETL log and validation
-- ---------------------------------------------------------------------
CREATE VIEW ccp_outputs.t6_etl_log AS
SELECT step, rows_loaded, run_at FROM dw.etl_log ORDER BY run_id DESC LIMIT 4;

CREATE VIEW ccp_outputs.t6_validation AS
SELECT 'Row count' AS check_name,
       (SELECT COUNT(*) FROM central.order_items oi JOIN central.orders o
             ON o.region = oi.region AND o.order_id = oi.order_id WHERE o.status <> 'CANCELLED')::numeric AS source_value,
       (SELECT COUNT(*) FROM dw.fact_sales)::numeric AS warehouse_value
UNION ALL
SELECT 'Total sales (Rs)',
       (SELECT SUM(oi.quantity * oi.unit_price) FROM central.order_items oi JOIN central.orders o
             ON o.region = oi.region AND o.order_id = oi.order_id WHERE o.status <> 'CANCELLED'),
       (SELECT SUM(sales_amount) FROM dw.fact_sales)
UNION ALL
SELECT 'Distinct orders',
       (SELECT COUNT(*) FROM central.orders WHERE status <> 'CANCELLED'),
       (SELECT COUNT(DISTINCT order_id) FROM dw.fact_sales);

CREATE VIEW ccp_outputs.t6_orphan_and_bad_rows AS
SELECT
    -- V3: no fact row without a matching dimension row (should be 0)
    (SELECT COUNT(*)
     FROM dw.fact_sales f
     LEFT JOIN dw.dim_date d    ON d.date_key = f.date_key
     LEFT JOIN dw.dim_product p ON p.product_key = f.product_key
     LEFT JOIN dw.dim_branch b  ON b.branch_key = f.branch_key
     WHERE d.date_key IS NULL OR p.product_key IS NULL OR b.branch_key IS NULL) AS orphan_fact_rows,
    -- V4: measures are consistent on every row (should be 0)
    (SELECT COUNT(*)
     FROM dw.fact_sales
     WHERE profit <> sales_amount - cost_amount OR quantity <= 0) AS bad_measure_rows;

-- ---------------------------------------------------------------------
-- Task 7 (file 07): analytical queries
-- ---------------------------------------------------------------------
CREATE VIEW ccp_outputs.t7_q1_monthly_branch_sales AS
SELECT d.month_no, d.month_name, b.branch_name,
       COUNT(DISTINCT f.order_id) AS orders,
       SUM(f.sales_amount)        AS sales_rs
FROM dw.fact_sales f
JOIN dw.dim_date   d ON d.date_key   = f.date_key
JOIN dw.dim_branch b ON b.branch_key = f.branch_key
WHERE d.year = 2026
GROUP BY d.month_no, d.month_name, b.branch_name
ORDER BY d.month_no, sales_rs DESC;

CREATE VIEW ccp_outputs.t7_q2_category_revenue AS
SELECT p.category_name,
       SUM(f.quantity)     AS units_sold,
       SUM(f.sales_amount) AS revenue_rs,
       SUM(f.profit)       AS profit_rs,
       ROUND(100.0 * SUM(f.sales_amount) / SUM(SUM(f.sales_amount)) OVER (), 1) AS revenue_share_pct
FROM dw.fact_sales f
JOIN dw.dim_product p ON p.product_key = f.product_key
GROUP BY p.category_name
ORDER BY revenue_rs DESC;

CREATE VIEW ccp_outputs.t7_q3_branch_ranking_growth AS
SELECT b.branch_name, b.region,
       SUM(f.sales_amount) FILTER (WHERE d.year = 2025) AS sales_2025,
       SUM(f.sales_amount) FILTER (WHERE d.year = 2026) AS sales_2026,
       ROUND(100.0 * (SUM(f.sales_amount) FILTER (WHERE d.year = 2026)
                    - SUM(f.sales_amount) FILTER (WHERE d.year = 2025))
                    / SUM(f.sales_amount) FILTER (WHERE d.year = 2025), 1) AS growth_pct,
       RANK() OVER (ORDER BY SUM(f.sales_amount) FILTER (WHERE d.year = 2026) DESC) AS rank_2026
FROM dw.fact_sales f
JOIN dw.dim_date   d ON d.date_key   = f.date_key
JOIN dw.dim_branch b ON b.branch_key = f.branch_key
WHERE d.month_no <= 11
GROUP BY b.branch_name, b.region
ORDER BY rank_2026;

CREATE VIEW ccp_outputs.t7_q4_sale_events AS
SELECT d.sale_event,
       COUNT(DISTINCT d.date_key)                               AS days,
       SUM(f.sales_amount)                                      AS total_sales_rs,
       ROUND(SUM(f.sales_amount) / COUNT(DISTINCT d.date_key))  AS avg_sales_per_day_rs
FROM dw.fact_sales f
JOIN dw.dim_date d ON d.date_key = f.date_key
GROUP BY d.sale_event
ORDER BY avg_sales_per_day_rs DESC;

-- ---------------------------------------------------------------------
-- Comments (shown in pgAdmin > Properties)
-- ---------------------------------------------------------------------
COMMENT ON VIEW ccp_outputs.t1_row_counts_per_node      IS 'Task 1 - file 01_schema_and_data.sql: row count of each table per node (central / south_node / north_node).';
COMMENT ON VIEW ccp_outputs.t3_privileges_summary       IS 'Task 3 - file 03_security_integrity.sql: privileges of branch_staff and management.';
COMMENT ON VIEW ccp_outputs.t4_orders_per_region_online IS 'Task 4 - file 04_integrated_prototype.sql, STEP 7c: Head Office report showing only regions whose node is online.';
COMMENT ON VIEW ccp_outputs.t6_etl_log                  IS 'Task 6 - file 06_warehouse_etl.sql: last ETL run (rows loaded per step).';
COMMENT ON VIEW ccp_outputs.t6_validation               IS 'Task 6 - file 06_warehouse_etl.sql, V1+V2: source vs warehouse row count, total sales and distinct orders.';
COMMENT ON VIEW ccp_outputs.t6_orphan_and_bad_rows      IS 'Task 6 - file 06_warehouse_etl.sql, V3+V4: orphan fact rows and bad measure rows (both should be 0).';
COMMENT ON VIEW ccp_outputs.t7_q1_monthly_branch_sales  IS 'Task 7 - file 07_analytics_queries.sql, Q1: monthly sales of each branch in 2026.';
COMMENT ON VIEW ccp_outputs.t7_q2_category_revenue      IS 'Task 7 - file 07_analytics_queries.sql, Q2: revenue, profit and share of each product category.';
COMMENT ON VIEW ccp_outputs.t7_q3_branch_ranking_growth IS 'Task 7 - file 07_analytics_queries.sql, Q3: branch ranking for 2026 with growth over 2025 (Jan-Nov).';
COMMENT ON VIEW ccp_outputs.t7_q4_sale_events           IS 'Task 7 - file 07_analytics_queries.sql, Q4: sale events vs normal days.';

COMMENT ON SCHEMA central     IS 'Central (logical) view of the distributed database: shared tables (branches, customers, products) and partitioned tables whose partitions live on the regional nodes.';
COMMENT ON SCHEMA south_node  IS 'SOUTH regional node (Karachi): holds the SOUTH fragments of inventory, orders, order_items and payments, plus a read-only product replica.';
COMMENT ON SCHEMA north_node  IS 'NORTH regional node (Lahore): holds the NORTH fragments of inventory, orders, order_items and payments, plus a read-only product replica.';
COMMENT ON SCHEMA dw          IS 'Data warehouse (Task 6): star schema with fact_sales and the date, product and branch dimensions, loaded by dw.run_etl().';
COMMENT ON SCHEMA ccp_outputs IS 'Demo views (file 08): one view per key output of Tasks 1, 3, 4, 6 and 7. Right-click a view > View/Edit Data > All Rows.';

-- ---------------------------------------------------------------------
-- Managers can read the outputs
-- ---------------------------------------------------------------------
GRANT USAGE ON SCHEMA ccp_outputs TO management;
GRANT SELECT ON ALL TABLES IN SCHEMA ccp_outputs TO management;

-- Check
SELECT table_name AS view_name, obj_description(('ccp_outputs.' || table_name)::regclass) AS description
FROM information_schema.views WHERE table_schema = 'ccp_outputs' ORDER BY table_name;
