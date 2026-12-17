/* =====================================================================
   ADBMS CCP  -  File 06: Data warehouse (Star Schema) + ETL + validation
   Covers: Task 6
   Run on: database ecommerce_ccp, after files 01-04.

   Star schema (schema "dw"):
       dim_date ----\
       dim_product --> fact_sales
       dim_branch --/
   GRAIN    : one row = one product line of one NON-cancelled order
   MEASURES : quantity, sales_amount, cost_amount, profit (all additive)
   ===================================================================== */

DROP SCHEMA IF EXISTS dw CASCADE;
CREATE SCHEMA dw;

-- ---------------------------------------------------------------------
-- 1. Dimension and fact tables
-- ---------------------------------------------------------------------
CREATE TABLE dw.dim_date (
    date_key    INT PRIMARY KEY,          -- e.g. 20251111
    full_date   DATE NOT NULL UNIQUE,
    day_name    VARCHAR(10) NOT NULL,
    month_no    INT  NOT NULL,
    month_name  VARCHAR(10) NOT NULL,
    quarter     INT  NOT NULL,
    year        INT  NOT NULL,
    is_weekend  BOOLEAN NOT NULL,
    sale_event  VARCHAR(20) NOT NULL      -- '11.11', 'White Friday', 'Normal day'
);

CREATE TABLE dw.dim_product (
    product_key   SERIAL PRIMARY KEY,     -- surrogate key
    product_id    INT NOT NULL,           -- natural key from central.products
    product_name  VARCHAR(100) NOT NULL,
    category_name VARCHAR(50)  NOT NULL,
    price_band    VARCHAR(10)  NOT NULL   -- Budget / Mid / Premium
);

CREATE TABLE dw.dim_branch (
    branch_key  SERIAL PRIMARY KEY,
    branch_id   INT NOT NULL,
    branch_name VARCHAR(60) NOT NULL,
    city        VARCHAR(40) NOT NULL,
    region      VARCHAR(10) NOT NULL
);

CREATE TABLE dw.fact_sales (
    sales_key    BIGSERIAL PRIMARY KEY,
    date_key     INT NOT NULL REFERENCES dw.dim_date(date_key),
    product_key  INT NOT NULL REFERENCES dw.dim_product(product_key),
    branch_key   INT NOT NULL REFERENCES dw.dim_branch(branch_key),
    order_id     INT NOT NULL,            -- degenerate dimension (to count orders)
    quantity     INT NOT NULL,
    sales_amount NUMERIC(12,2) NOT NULL,
    cost_amount  NUMERIC(12,2) NOT NULL,
    profit       NUMERIC(12,2) NOT NULL
);

CREATE TABLE dw.etl_log (
    run_id      SERIAL PRIMARY KEY,
    run_at      TIMESTAMP NOT NULL DEFAULT now(),
    step        VARCHAR(30) NOT NULL,
    rows_loaded INT NOT NULL
);

-- ---------------------------------------------------------------------
-- 2. ETL procedure: Extract from the operational nodes, Transform, Load
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE dw.run_etl()
LANGUAGE plpgsql AS $$
DECLARE n INT;
BEGIN
    TRUNCATE dw.fact_sales, dw.dim_date, dw.dim_product, dw.dim_branch RESTART IDENTITY;

    -- dim_date: one row per calendar day in the sales period
    INSERT INTO dw.dim_date
    SELECT to_char(d, 'YYYYMMDD')::int, d, trim(to_char(d, 'Day')),
           EXTRACT(MONTH FROM d), trim(to_char(d, 'Month')), EXTRACT(QUARTER FROM d), EXTRACT(YEAR FROM d),
           EXTRACT(ISODOW FROM d) IN (6, 7),
           CASE WHEN to_char(d, 'MM-DD') = '11-11' THEN '11.11'
                WHEN d::date IN (DATE '2025-03-31', DATE '2026-03-20') THEN 'Eid ul Fitr'
                WHEN EXTRACT(MONTH FROM d) = 11 AND EXTRACT(ISODOW FROM d) = 5 AND EXTRACT(DAY FROM d) BETWEEN 22 AND 28
                     THEN 'White Friday'
                ELSE 'Normal day' END
    FROM generate_series((SELECT min(order_date)::date FROM central.orders),
                         (SELECT max(order_date)::date FROM central.orders), interval '1 day') AS g(d);
    GET DIAGNOSTICS n = ROW_COUNT;  INSERT INTO dw.etl_log (step, rows_loaded) VALUES ('dim_date', n);

    -- dim_product: join product + category (denormalise), add a price band
    INSERT INTO dw.dim_product (product_id, product_name, category_name, price_band)
    SELECT p.product_id, p.product_name, c.category_name,
           CASE WHEN p.unit_price < 5000 THEN 'Budget' WHEN p.unit_price < 50000 THEN 'Mid' ELSE 'Premium' END
    FROM central.products p JOIN central.categories c ON c.category_id = p.category_id;
    GET DIAGNOSTICS n = ROW_COUNT;  INSERT INTO dw.etl_log (step, rows_loaded) VALUES ('dim_product', n);

    INSERT INTO dw.dim_branch (branch_id, branch_name, city, region)
    SELECT branch_id, branch_name, city, region FROM central.branches;
    GET DIAGNOSTICS n = ROW_COUNT;  INSERT INTO dw.etl_log (step, rows_loaded) VALUES ('dim_branch', n);

    -- fact_sales: order lines from BOTH regional nodes, cancelled orders removed,
    -- natural keys swapped for surrogate keys, measures calculated
    INSERT INTO dw.fact_sales (date_key, product_key, branch_key, order_id, quantity, sales_amount, cost_amount, profit)
    SELECT to_char(o.order_date, 'YYYYMMDD')::int,
           dp.product_key, db.branch_key, o.order_id, oi.quantity,
           oi.quantity * oi.unit_price,
           oi.quantity * p.cost_price,
           oi.quantity * (oi.unit_price - p.cost_price)
    FROM central.orders o
    JOIN central.order_items oi ON oi.region = o.region AND oi.order_id = o.order_id
    JOIN central.products    p  ON p.product_id = oi.product_id
    JOIN dw.dim_product      dp ON dp.product_id = oi.product_id
    JOIN dw.dim_branch       db ON db.branch_id  = o.branch_id
    WHERE o.status <> 'CANCELLED';
    GET DIAGNOSTICS n = ROW_COUNT;  INSERT INTO dw.etl_log (step, rows_loaded) VALUES ('fact_sales', n);
END $$;

CREATE INDEX idx_fact_date    ON dw.fact_sales (date_key);
CREATE INDEX idx_fact_branch  ON dw.fact_sales (branch_key);
CREATE INDEX idx_fact_product ON dw.fact_sales (product_key);

GRANT USAGE ON SCHEMA dw TO management;          -- managers can read the warehouse
GRANT SELECT ON ALL TABLES IN SCHEMA dw TO management;

-- ---------------------------------------------------------------------
-- 3. Run the ETL
-- ---------------------------------------------------------------------
CALL dw.run_etl();
SELECT step, rows_loaded, run_at FROM dw.etl_log ORDER BY run_id DESC LIMIT 4;

-- ---------------------------------------------------------------------
-- 4. Validation: the warehouse must agree with the source system
-- ---------------------------------------------------------------------
-- V1 + V2: row count and revenue match the source exactly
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

-- V3: no fact row without a matching dimension row (should be 0)
SELECT COUNT(*) AS orphan_fact_rows
FROM dw.fact_sales f
LEFT JOIN dw.dim_date d    ON d.date_key = f.date_key
LEFT JOIN dw.dim_product p ON p.product_key = f.product_key
LEFT JOIN dw.dim_branch b  ON b.branch_key = f.branch_key
WHERE d.date_key IS NULL OR p.product_key IS NULL OR b.branch_key IS NULL;

-- V4: measures are consistent on every row (should be 0)
SELECT COUNT(*) AS bad_measure_rows
FROM dw.fact_sales
WHERE profit <> sales_amount - cost_amount OR quantity <= 0;
