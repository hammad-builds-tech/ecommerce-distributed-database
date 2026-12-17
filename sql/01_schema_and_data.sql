/* =====================================================================
   ADBMS CCP (Assignment 3)  -  File 01: Distributed schema + sample data
   Covers: Task 1 (distributed architecture) and the base for Tasks 2-7
   DBMS  : PostgreSQL 19.0, run in pgAdmin 4 (v9.20) Query Tool
   Run on: database  ecommerce_ccp   (create it first, see README)

   Design (hybrid architecture, simulated with schemas on one server):
     central     = Head Office node. Master data shared by all branches:
                   branches, customers, categories, products.
                   It also owns the "global" parent tables.
     south_node  = Regional node for Karachi + Hyderabad branches.
     north_node  = Regional node for Lahore + Islamabad branches.
   Horizontal fragmentation: inventory, orders, order_items and payments
   are LIST-partitioned by region. Each fragment (partition) is stored in
   its region's schema, so a branch reads and writes its own data locally.
   Replication: the product catalogue is copied to every regional node as
   a materialized view (refreshed = replica synchronised).
   ===================================================================== */

DROP SCHEMA IF EXISTS ccp_outputs, dw, south_node, north_node, central CASCADE;
CREATE SCHEMA central;
CREATE SCHEMA south_node;
CREATE SCHEMA north_node;

-- ---------------------------------------------------------------------
-- 1. Shared master data (Head Office)
-- ---------------------------------------------------------------------
CREATE TABLE central.branches (
    branch_id    INT          PRIMARY KEY,
    branch_name  VARCHAR(60)  NOT NULL UNIQUE,
    city         VARCHAR(40)  NOT NULL,
    region       VARCHAR(10)  NOT NULL CHECK (region IN ('SOUTH','NORTH')),
    opened_on    DATE         NOT NULL,
    UNIQUE (branch_id, region)          -- lets child tables check branch/region pairs
);

CREATE TABLE central.customers (
    customer_id  SERIAL       PRIMARY KEY,
    full_name    VARCHAR(80)  NOT NULL,
    email        VARCHAR(120) NOT NULL UNIQUE CHECK (email LIKE '%_@_%._%'),
    phone        VARCHAR(15)  NOT NULL,          -- sensitive
    city         VARCHAR(40)  NOT NULL,
    home_region  VARCHAR(10)  NOT NULL CHECK (home_region IN ('SOUTH','NORTH')),
    joined_on    DATE         NOT NULL
);

CREATE TABLE central.categories (
    category_id   INT         PRIMARY KEY,
    category_name VARCHAR(50) NOT NULL UNIQUE
);

CREATE TABLE central.products (
    product_id   SERIAL        PRIMARY KEY,
    product_name VARCHAR(100)  NOT NULL,
    category_id  INT           NOT NULL REFERENCES central.categories(category_id),
    unit_price   NUMERIC(10,2) NOT NULL CHECK (unit_price > 0),
    cost_price   NUMERIC(10,2) NOT NULL CHECK (cost_price > 0),   -- sensitive
    CHECK (cost_price < unit_price)
);

-- ---------------------------------------------------------------------
-- 2. Fragmented operational data (parent tables + one fragment per node)
-- ---------------------------------------------------------------------
CREATE TABLE central.inventory (
    region       VARCHAR(10) NOT NULL,
    branch_id    INT         NOT NULL,
    product_id   INT         NOT NULL REFERENCES central.products(product_id),
    qty_on_hand  INT         NOT NULL CHECK (qty_on_hand >= 0),   -- stock can never go negative
    reorder_level INT        NOT NULL DEFAULT 5,
    PRIMARY KEY (region, branch_id, product_id),
    FOREIGN KEY (branch_id, region) REFERENCES central.branches(branch_id, region)
) PARTITION BY LIST (region);

CREATE TABLE central.orders (
    region       VARCHAR(10)   NOT NULL,
    order_id     INT           NOT NULL,
    customer_id  INT           NOT NULL REFERENCES central.customers(customer_id),
    branch_id    INT           NOT NULL,
    order_date   TIMESTAMP     NOT NULL,
    status       VARCHAR(12)   NOT NULL DEFAULT 'CONFIRMED'
                 CHECK (status IN ('CONFIRMED','DELIVERED','CANCELLED')),
    total_amount NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (total_amount >= 0),
    PRIMARY KEY (region, order_id),
    FOREIGN KEY (branch_id, region) REFERENCES central.branches(branch_id, region)
) PARTITION BY LIST (region);

CREATE TABLE central.order_items (
    region      VARCHAR(10)   NOT NULL,
    order_id    INT           NOT NULL,
    product_id  INT           NOT NULL REFERENCES central.products(product_id),
    quantity    INT           NOT NULL CHECK (quantity > 0),
    unit_price  NUMERIC(10,2) NOT NULL CHECK (unit_price > 0),
    PRIMARY KEY (region, order_id, product_id),
    FOREIGN KEY (region, order_id) REFERENCES central.orders(region, order_id) ON DELETE CASCADE
) PARTITION BY LIST (region);

CREATE TABLE central.payments (
    region      VARCHAR(10)   NOT NULL,
    payment_id  INT           NOT NULL,
    order_id    INT           NOT NULL,
    method      VARCHAR(15)   NOT NULL CHECK (method IN ('COD','CARD','JAZZCASH','EASYPAISA')),
    amount      NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    card_last4  CHAR(4),                                   -- sensitive
    paid_at     TIMESTAMP     NOT NULL,
    PRIMARY KEY (region, payment_id),
    FOREIGN KEY (region, order_id) REFERENCES central.orders(region, order_id) ON DELETE CASCADE
) PARTITION BY LIST (region);

-- Fragments: each one physically lives in its regional node (schema)
CREATE TABLE south_node.inventory   PARTITION OF central.inventory   FOR VALUES IN ('SOUTH');
CREATE TABLE north_node.inventory   PARTITION OF central.inventory   FOR VALUES IN ('NORTH');
CREATE TABLE south_node.orders      PARTITION OF central.orders      FOR VALUES IN ('SOUTH');
CREATE TABLE north_node.orders      PARTITION OF central.orders      FOR VALUES IN ('NORTH');
CREATE TABLE south_node.order_items PARTITION OF central.order_items FOR VALUES IN ('SOUTH');
CREATE TABLE north_node.order_items PARTITION OF central.order_items FOR VALUES IN ('NORTH');
CREATE TABLE south_node.payments    PARTITION OF central.payments    FOR VALUES IN ('SOUTH');
CREATE TABLE north_node.payments    PARTITION OF central.payments    FOR VALUES IN ('NORTH');

-- Health of each regional node (used to simulate a node or network failure)
CREATE TABLE central.node_status (
    region     VARCHAR(10) PRIMARY KEY CHECK (region IN ('SOUTH','NORTH')),
    is_online  BOOLEAN     NOT NULL DEFAULT true
);
INSERT INTO central.node_status VALUES ('SOUTH', true), ('NORTH', true);

CREATE SEQUENCE central.order_id_seq;     -- global ID service, so IDs never clash between nodes
CREATE SEQUENCE central.payment_id_seq;

CREATE INDEX idx_orders_branch_date ON central.orders (branch_id, order_date);  -- idea carried from Assignment 2
CREATE INDEX idx_orders_customer    ON central.orders (customer_id);

-- ---------------------------------------------------------------------
-- 3. Sample data (reproducible: setseed gives the same rows every run)
-- ---------------------------------------------------------------------
SELECT setseed(0.33);

INSERT INTO central.branches VALUES
 (1,'Karachi Central','Karachi','SOUTH','2019-03-01'),
 (2,'Karachi Clifton','Karachi','SOUTH','2021-07-15'),
 (3,'Hyderabad Qasimabad','Hyderabad','SOUTH','2022-02-10'),
 (4,'Lahore Gulberg','Lahore','NORTH','2019-09-20'),
 (5,'Lahore DHA','Lahore','NORTH','2023-01-05'),
 (6,'Islamabad F-7','Islamabad','NORTH','2020-11-11');

INSERT INTO central.categories VALUES
 (1,'Mobiles'),(2,'Laptops'),(3,'Home Appliances'),(4,'Fashion'),(5,'Health & Beauty'),(6,'Groceries');

-- 60 products, 10 per category, prices inside a realistic range per category
INSERT INTO central.products (product_name, category_id, unit_price, cost_price)
SELECT name, cat, price, round(price * 0.75, 2)
FROM (
  SELECT (ARRAY['Mobile','Laptop','Appliance','Apparel','Beauty Item','Grocery Pack'])[c]
         || ' ' || (ARRAY['Alpha','Nova','Prime','Max','Lite','Pro','Edge','Plus','Air','Ultra'])[n] AS name,
         c AS cat,
         (round((ARRAY[25000,90000,30000,1500,800,400])[c] * (0.6 + random()*1.4) / 10) * 10 - 1)::numeric(10,2) AS price
  FROM generate_series(1,6) c, generate_series(1,10) n
) p;

-- 300 customers (60% in the South because Karachi is the biggest market)
INSERT INTO central.customers (full_name, email, phone, city, home_region, joined_on)
SELECT fn || ' ' || ln,
       lower(fn) || '.' || lower(ln) || i || '@mail.pk',
       '03' || lpad((floor(random()*1000000000))::text, 9, '0'),
       city,
       CASE WHEN city IN ('Karachi','Hyderabad') THEN 'SOUTH' ELSE 'NORTH' END,
       DATE '2024-01-01' + floor(random()*400)::int
FROM (
  SELECT i,
    (ARRAY['Ali','Ahmed','Hassan','Bilal','Usman','Ayesha','Fatima','Zainab','Hira','Sana','Omar','Hamza'])[1+floor(random()*12)::int] AS fn,
    (ARRAY['Khan','Malik','Sheikh','Qureshi','Javed','Raza','Siddiqui','Butt','Mirza','Iqbal'])[1+floor(random()*10)::int] AS ln,
    CASE WHEN random() < 0.45 THEN 'Karachi' WHEN random() < 0.27 THEN 'Hyderabad'
         WHEN random() < 0.6 THEN 'Lahore' ELSE 'Islamabad' END AS city
  FROM generate_series(1,300) i
) c;

-- Inventory: every product in every branch (6 x 60 = 360 rows)
INSERT INTO central.inventory (region, branch_id, product_id, qty_on_hand, reorder_level)
SELECT b.region, b.branch_id, p.product_id, 5 + floor(random()*60)::int, 10
FROM central.branches b CROSS JOIN central.products p;

-- 3,000 orders, Jan 2025 - Nov 2026, mostly placed at a branch in the customer's region
INSERT INTO central.orders (region, order_id, customer_id, branch_id, order_date, status)
SELECT b.region, nextval('central.order_id_seq'), o.customer_id, b.branch_id, o.order_date, o.status
FROM (
  SELECT c.customer_id, c.home_region,
         CASE WHEN random() < 0.12   -- 12% of orders fall on sale days (11.11, White Friday, Eid)
              THEN (ARRAY[DATE '2025-03-31', DATE '2025-11-11', DATE '2025-11-28',
                          DATE '2026-03-20', DATE '2026-11-11', DATE '2026-11-27'])[1 + floor(random()*6)::int]
                   + random() * interval '24 hours'
              ELSE TIMESTAMP '2025-01-01' + power(random(), 0.8) * (TIMESTAMP '2026-11-30' - TIMESTAMP '2025-01-01')  -- skewed later = business grows
         END AS order_date,
         CASE WHEN random() < 0.08 THEN 'CANCELLED' ELSE 'DELIVERED' END AS status,
         random() AS r
  FROM (SELECT g, 1 + floor(random()*300)::int AS cust FROM generate_series(1,3000) g) pick
  JOIN central.customers c ON c.customer_id = pick.cust
) o
JOIN LATERAL (
  SELECT * FROM central.branches b
  WHERE b.region = CASE WHEN o.r < 0.9 THEN o.home_region
                        WHEN o.home_region = 'SOUTH' THEN 'NORTH' ELSE 'SOUTH' END
  ORDER BY random() + 0*o.r LIMIT 1
) b ON true
ORDER BY o.order_date;

-- 1 to 3 different products per order, price copied at time of sale
INSERT INTO central.order_items (region, order_id, product_id, quantity, unit_price)
SELECT DISTINCT ON (o.order_id, p.product_id)
       o.region, o.order_id, p.product_id,
       CASE WHEN p.unit_price > 20000 THEN 1 ELSE 1 + floor(random()*3)::int END,
       p.unit_price
FROM central.orders o
CROSS JOIN LATERAL (SELECT 1 + floor(random()*60)::int AS pid
                    FROM generate_series(1, 1 + floor(random()*3)::int + 0*o.order_id)) pick
JOIN central.products p ON p.product_id = pick.pid
ORDER BY o.order_id, p.product_id;

UPDATE central.orders o
SET total_amount = s.total
FROM (SELECT region, order_id, SUM(quantity*unit_price) AS total
      FROM central.order_items GROUP BY region, order_id) s
WHERE o.region = s.region AND o.order_id = s.order_id;

-- One payment for every order that was not cancelled
INSERT INTO central.payments (region, payment_id, order_id, method, amount, card_last4, paid_at)
SELECT o.region, nextval('central.payment_id_seq'), o.order_id, m.method, o.total_amount,
       CASE WHEN m.method = 'CARD' THEN lpad(floor(random()*10000)::text, 4, '0') END,
       o.order_date + interval '5 minutes'
FROM central.orders o
CROSS JOIN LATERAL (SELECT (ARRAY['COD','COD','CARD','JAZZCASH','EASYPAISA'])[1+floor(random()*5)::int + 0*o.order_id] AS method) m
WHERE o.status <> 'CANCELLED'
ORDER BY o.order_id;

-- ---------------------------------------------------------------------
-- 4. Replication: read-only copy of the product catalogue on each node
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW south_node.products_replica AS
    SELECT product_id, product_name, category_id, unit_price FROM central.products;
CREATE MATERIALIZED VIEW north_node.products_replica AS
    SELECT product_id, product_name, category_id, unit_price FROM central.products;

ANALYZE;

-- ---------------------------------------------------------------------
-- 5. Check: where does each row live? (Task 1 evidence)
-- ---------------------------------------------------------------------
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
