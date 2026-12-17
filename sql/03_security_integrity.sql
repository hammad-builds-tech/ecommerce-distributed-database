/* =====================================================================
   ADBMS CCP  -  File 03: Security (roles, privileges, row-level security)
                          and integrity constraints
   Covers: Task 3
   Run on: database ecommerce_ccp, after files 01 and 02.
   Demo  : run PART 1-2 once, then run each TEST block on its own (F5).
           Some tests end in "permission denied" on purpose.
   ===================================================================== */

-- =====================================================================
-- PART 1: Roles and users
--   branch_staff : works at a branch, sees ONLY its own region's orders and
--                  stock, cannot see customer email/phone, payments or cost price
--   management   : read-only access to everything (all regions, all columns)
-- =====================================================================
DO $$
DECLARE r TEXT;
BEGIN
  FOREACH r IN ARRAY ARRAY['staff_karachi','staff_lahore','manager_hq','branch_staff','management'] LOOP
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
      EXECUTE format('DROP OWNED BY %I', r);
      EXECUTE format('DROP ROLE %I', r);
    END IF;
  END LOOP;
END $$;

CREATE ROLE branch_staff NOLOGIN;
CREATE ROLE management   NOLOGIN;
CREATE ROLE staff_karachi LOGIN PASSWORD 'Staff@123'   IN ROLE branch_staff;
CREATE ROLE staff_lahore  LOGIN PASSWORD 'Staff@123'   IN ROLE branch_staff;
CREATE ROLE manager_hq    LOGIN PASSWORD 'Manager@123' IN ROLE management;

-- Which region each staff user belongs to
DROP TABLE IF EXISTS central.staff_assignment;
CREATE TABLE central.staff_assignment (
    username VARCHAR(40) PRIMARY KEY,
    region   VARCHAR(10) NOT NULL CHECK (region IN ('SOUTH','NORTH'))
);
INSERT INTO central.staff_assignment VALUES ('staff_karachi','SOUTH'), ('staff_lahore','NORTH');

-- =====================================================================
-- PART 2: Privileges
-- =====================================================================
REVOKE ALL ON ALL TABLES IN SCHEMA central, south_node, north_node FROM PUBLIC;
GRANT USAGE ON SCHEMA central TO branch_staff, management;

-- Branch staff: catalogue and own-region operations only
GRANT SELECT ON central.branches, central.categories, central.staff_assignment TO branch_staff;
GRANT SELECT (product_id, product_name, category_id, unit_price) ON central.products  TO branch_staff;  -- no cost_price
GRANT SELECT (customer_id, full_name, city)                      ON central.customers TO branch_staff;  -- no email/phone
GRANT SELECT ON central.inventory, central.orders, central.order_items TO branch_staff;
-- (no privilege at all on central.payments, and no UPDATE/DELETE anywhere)

-- Staff place orders ONLY through the safe procedure from file 02
ALTER PROCEDURE central.place_order(INT, INT, INT, INT, VARCHAR, INT) SECURITY DEFINER;
REVOKE ALL ON PROCEDURE central.place_order(INT, INT, INT, INT, VARCHAR, INT) FROM PUBLIC;
REVOKE ALL ON PROCEDURE central.place_order_unsafe(INT, INT, INT, INT, VARCHAR, INT) FROM PUBLIC;
GRANT EXECUTE ON PROCEDURE central.place_order(INT, INT, INT, INT, VARCHAR, INT) TO branch_staff;

-- Management: read everything, change nothing
GRANT SELECT ON ALL TABLES IN SCHEMA central TO management;

-- Row-Level Security: staff see only rows of their own region
ALTER TABLE central.orders      ENABLE ROW LEVEL SECURITY;
ALTER TABLE central.order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE central.inventory   ENABLE ROW LEVEL SECURITY;

CREATE POLICY staff_own_region ON central.orders FOR SELECT TO branch_staff
    USING (region = (SELECT region FROM central.staff_assignment WHERE username = current_user));
CREATE POLICY staff_own_region ON central.order_items FOR SELECT TO branch_staff
    USING (region = (SELECT region FROM central.staff_assignment WHERE username = current_user));
CREATE POLICY staff_own_region ON central.inventory FOR SELECT TO branch_staff
    USING (region = (SELECT region FROM central.staff_assignment WHERE username = current_user));

CREATE POLICY management_all ON central.orders      FOR SELECT TO management USING (true);
CREATE POLICY management_all ON central.order_items FOR SELECT TO management USING (true);
CREATE POLICY management_all ON central.inventory   FOR SELECT TO management USING (true);

-- =====================================================================
-- PART 3: Integrity constraints (declared in file 01, plus one trigger)
--   IC-1  CHECK (qty_on_hand >= 0)                stock never negative
--   IC-2  FK (branch_id, region) -> branches      a branch's rows can only go to its own region/node
--   IC-3  CHECK (cost_price < unit_price)         no product sold below cost
--   IC-4  UNIQUE email + CHECK email format       one account per email
--   IC-5  Trigger: every price change is audited  (accountability)
-- =====================================================================
DROP TABLE IF EXISTS central.price_audit;
CREATE TABLE central.price_audit (
    audit_id   SERIAL PRIMARY KEY,
    product_id INT NOT NULL,
    old_price  NUMERIC(10,2),
    new_price  NUMERIC(10,2),
    changed_by TEXT      NOT NULL DEFAULT current_user,
    changed_at TIMESTAMP NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION central.log_price_change() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.unit_price <> OLD.unit_price THEN
        INSERT INTO central.price_audit (product_id, old_price, new_price)
        VALUES (OLD.product_id, OLD.unit_price, NEW.unit_price);
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_price_audit
AFTER UPDATE OF unit_price ON central.products
FOR EACH ROW EXECUTE FUNCTION central.log_price_change();

-- Summary of who can do what (evidence for the report)
SELECT grantee, table_schema || '.' || table_name AS object, string_agg(DISTINCT privilege_type, ', ') AS privileges
FROM information_schema.role_table_grants
WHERE grantee IN ('branch_staff','management')
GROUP BY grantee, object ORDER BY grantee, object;

-- =====================================================================
-- TESTS  (run one block at a time)
-- =====================================================================
-- TEST 1: Karachi staff sees only SOUTH orders
SET ROLE staff_karachi;
SELECT region, COUNT(*) AS orders_visible FROM central.orders GROUP BY region;
RESET ROLE;

-- TEST 2: Lahore staff sees only NORTH orders
SET ROLE staff_lahore;
SELECT region, COUNT(*) AS orders_visible FROM central.orders GROUP BY region;
RESET ROLE;

-- TEST 3: Manager sees all regions
SET ROLE manager_hq;
SELECT region, COUNT(*) AS orders_visible FROM central.orders GROUP BY region;
RESET ROLE;

-- TEST 4: Staff can read allowed customer columns ...
SET ROLE staff_karachi;
SELECT customer_id, full_name, city FROM central.customers LIMIT 3;
-- ... but NOT email/phone  -> ERROR: permission denied for table customers
SELECT full_name, email, phone FROM central.customers LIMIT 3;
RESET ROLE;

-- TEST 5: Staff cannot read payments -> ERROR: permission denied for table payments
SET ROLE staff_karachi;
SELECT * FROM central.payments LIMIT 3;
RESET ROLE;

-- TEST 6: Staff cannot change prices -> ERROR: permission denied for table products
SET ROLE staff_karachi;
UPDATE central.products SET unit_price = 1 WHERE product_id = 1;
RESET ROLE;

-- TEST 7: Manager is read-only -> ERROR: permission denied for table orders
SET ROLE manager_hq;
DELETE FROM central.orders WHERE order_id = 1;
RESET ROLE;

-- TEST 8: Staff CAN place an order through the procedure
SET ROLE staff_karachi;
CALL central.place_order(15, 2, 10, 1, 'COD');
RESET ROLE;

-- TEST 9: IC-2 blocks a Karachi branch row in the NORTH node
--   ERROR: insert or update on table "inventory" violates foreign key constraint
INSERT INTO central.inventory (region, branch_id, product_id, qty_on_hand) VALUES ('NORTH', 1, 1, 10);

-- TEST 10: IC-3 blocks selling below cost
--   ERROR: new row for relation "products" violates check constraint "products_check"
UPDATE central.products SET unit_price = 100 WHERE product_id = 1;

-- TEST 11: IC-4 blocks a duplicate email
--   ERROR: duplicate key value violates unique constraint "customers_email_key"
INSERT INTO central.customers (full_name, email, phone, city, home_region, joined_on)
SELECT 'Copy Cat', email, '03001234567', 'Karachi', 'SOUTH', current_date FROM central.customers LIMIT 1;

-- TEST 12: IC-5 trigger logs a valid price change
UPDATE central.products SET unit_price = unit_price + 500 WHERE product_id = 3;
SELECT * FROM central.price_audit ORDER BY audit_id DESC LIMIT 5;
