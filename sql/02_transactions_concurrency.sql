/* =====================================================================
   ADBMS CCP  -  File 02: Transaction management and concurrency control
   Covers: Task 2  (last unit, two customers at the same time)
   Run on: database ecommerce_ccp, after file 01.

   HOW TO DEMO IN pgAdmin  (select a PART with the mouse and press F5;
   pgAdmin stops at the first ERROR, and some errors here are on purpose)
     1. Run PART 1 once (creates the procedures).
     2. Run PART 2 (sets product 1 at Karachi Central to exactly 1 unit).
     3. Open TWO Query Tool tabs on ecommerce_ccp (Tab A and Tab B).
        Run the PART 3 lines one step at a time in the tab shown.
     4. Run PART 4 to see the final inventory and orders.
   ===================================================================== */

-- =====================================================================
-- PART 1: Safe order procedure (row lock with SELECT ... FOR UPDATE)
-- =====================================================================
CREATE OR REPLACE PROCEDURE central.place_order(
    p_customer_id INT,
    p_branch_id   INT,
    p_product_id  INT,
    p_qty         INT,
    p_method      VARCHAR,
    INOUT p_order_id INT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_region VARCHAR(10);
    v_stock  INT;
    v_price  NUMERIC(10,2);
BEGIN
    SELECT region INTO v_region FROM central.branches WHERE branch_id = p_branch_id;

    -- Step 0: the branch's regional node must be reachable
    IF NOT (SELECT is_online FROM central.node_status WHERE region = v_region) THEN
        RAISE EXCEPTION 'Order rejected: % node is offline, please retry later', v_region;
    END IF;

    -- Step 1: lock this branch's stock row. A second buyer WAITS here
    -- until the first transaction commits or rolls back.
    SELECT qty_on_hand INTO v_stock
    FROM central.inventory
    WHERE region = v_region AND branch_id = p_branch_id AND product_id = p_product_id
    FOR UPDATE;

    -- Step 2: check stock after getting the lock (sees the latest value)
    IF v_stock < p_qty THEN
        RAISE EXCEPTION 'Order rejected: only % unit(s) of product % left at branch %',
                        v_stock, p_product_id, p_branch_id;
    END IF;

    -- Step 3: reduce stock, create order, order line and payment
    UPDATE central.inventory
    SET qty_on_hand = qty_on_hand - p_qty
    WHERE region = v_region AND branch_id = p_branch_id AND product_id = p_product_id;

    SELECT unit_price INTO v_price FROM central.products WHERE product_id = p_product_id;
    p_order_id := nextval('central.order_id_seq');

    INSERT INTO central.orders (region, order_id, customer_id, branch_id, order_date, status, total_amount)
    VALUES (v_region, p_order_id, p_customer_id, p_branch_id, now(), 'CONFIRMED', v_price * p_qty);

    INSERT INTO central.order_items VALUES (v_region, p_order_id, p_product_id, p_qty, v_price);

    INSERT INTO central.payments (region, payment_id, order_id, method, amount, paid_at)
    VALUES (v_region, nextval('central.payment_id_seq'), p_order_id, p_method, v_price * p_qty, now());

    RAISE NOTICE 'Order % placed. Stock left: %', p_order_id, v_stock - p_qty;
END;
$$;

-- Unsafe version for comparison: reads stock WITHOUT a lock and writes
-- back a value computed from that old read (classic lost-update bug).
CREATE OR REPLACE PROCEDURE central.place_order_unsafe(
    p_customer_id INT, p_branch_id INT, p_product_id INT, p_qty INT, p_method VARCHAR,
    INOUT p_order_id INT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_region VARCHAR(10);
    v_stock  INT;
    v_price  NUMERIC(10,2);
BEGIN
    SELECT region INTO v_region FROM central.branches WHERE branch_id = p_branch_id;
    SELECT qty_on_hand INTO v_stock FROM central.inventory            -- no FOR UPDATE
    WHERE region = v_region AND branch_id = p_branch_id AND product_id = p_product_id;
    IF v_stock < p_qty THEN
        RAISE EXCEPTION 'Order rejected: only % unit(s) left', v_stock;
    END IF;
    PERFORM pg_sleep(5);   -- "slow" payment step, gives the other buyer time to read the same stock
    UPDATE central.inventory SET qty_on_hand = v_stock - p_qty
    WHERE region = v_region AND branch_id = p_branch_id AND product_id = p_product_id;
    SELECT unit_price INTO v_price FROM central.products WHERE product_id = p_product_id;
    p_order_id := nextval('central.order_id_seq');
    INSERT INTO central.orders (region, order_id, customer_id, branch_id, order_date, status, total_amount)
    VALUES (v_region, p_order_id, p_customer_id, p_branch_id, now(), 'CONFIRMED', v_price * p_qty);
    INSERT INTO central.order_items VALUES (v_region, p_order_id, p_product_id, p_qty, v_price);
    RAISE NOTICE 'UNSAFE order % placed. Stock written: %', p_order_id, v_stock - p_qty;
END;
$$;

-- =====================================================================
-- PART 2: Prepare the test - exactly ONE unit left
-- =====================================================================
UPDATE central.inventory SET qty_on_hand = 1
WHERE branch_id = 1 AND product_id = 1;          -- Mobile Alpha at Karachi Central

SELECT b.branch_name, p.product_name, i.qty_on_hand
FROM central.inventory i
JOIN central.branches b ON b.branch_id = i.branch_id
JOIN central.products p ON p.product_id = i.product_id
WHERE i.branch_id = 1 AND i.product_id = 1;

-- =====================================================================
-- PART 3: Two customers buy the last unit at the same time
-- (run each line in the tab shown, in this order)
-- =====================================================================
-- [Tab A] step 1:  BEGIN;
-- [Tab A] step 2:  CALL central.place_order(101, 1, 1, 1, 'CARD');      -- gets the lock, stock 1 -> 0
-- [Tab B] step 3:  BEGIN;
-- [Tab B] step 4:  CALL central.place_order(202, 1, 1, 1, 'JAZZCASH');  -- WAITS (spinner) for Tab A's lock
-- [Tab A] step 5:  COMMIT;                                               -- Tab B wakes up now
--                  Tab B shows: ERROR: Order rejected: only 0 unit(s) of product 1 left at branch 1
-- [Tab B] step 6:  ROLLBACK;                                             -- nothing from customer 202 is saved

-- While Tab B is waiting, run this in a third tab to SEE the lock wait:
SELECT pid, state, wait_event_type, pg_blocking_pids(pid) AS blocked_by, left(query, 60) AS last_query
FROM pg_stat_activity
WHERE datname = current_database() AND backend_type = 'client backend' AND pid <> pg_backend_pid();

-- =====================================================================
-- PART 4: Final state - one order, stock 0, never negative
-- =====================================================================
SELECT i.qty_on_hand AS stock_left
FROM central.inventory i WHERE i.branch_id = 1 AND i.product_id = 1;

SELECT o.order_id, o.customer_id, o.branch_id, o.status, o.total_amount, o.order_date
FROM central.orders o
JOIN central.order_items oi ON oi.region = o.region AND oi.order_id = o.order_id
WHERE o.branch_id = 1 AND oi.product_id = 1 AND o.order_date::date = current_date;

-- =====================================================================
-- PART 5: Rollback / failure behaviour
-- =====================================================================
-- 5a. Asking for more than the stock: the whole transaction is undone
UPDATE central.inventory SET qty_on_hand = 3 WHERE branch_id = 2 AND product_id = 5;
CALL central.place_order(150, 2, 5, 10, 'COD');   -- ERROR: only 3 unit(s) left -> nothing saved
SELECT qty_on_hand FROM central.inventory WHERE branch_id = 2 AND product_id = 5;   -- still 3

-- 5b. Manual ROLLBACK: the order is placed, then cancelled before COMMIT
BEGIN;
CALL central.place_order(150, 2, 5, 1, 'COD');              -- stock 3 -> 2 inside the transaction
SELECT qty_on_hand FROM central.inventory WHERE branch_id = 2 AND product_id = 5;   -- 2 (only this session sees it)
ROLLBACK;
SELECT qty_on_hand FROM central.inventory WHERE branch_id = 2 AND product_id = 5;   -- back to 3

-- 5c. Integrity safety net: the CHECK constraint blocks negative stock even if code is wrong
UPDATE central.inventory SET qty_on_hand = qty_on_hand - 100 WHERE branch_id = 2 AND product_id = 5;
-- ERROR: new row for relation "inventory" violates check constraint "inventory_qty_on_hand_check"

-- =====================================================================
-- PART 6 (optional): what goes wrong WITHOUT the lock
-- =====================================================================
-- UPDATE central.inventory SET qty_on_hand = 1 WHERE branch_id = 1 AND product_id = 2;
-- [Tab A] CALL central.place_order_unsafe(103, 1, 2, 1, 'CARD');   -- start, then within 5 s:
-- [Tab B] CALL central.place_order_unsafe(204, 1, 2, 1, 'COD');
-- Both succeed: 2 orders for 1 unit (oversold), stock shows 0.
-- Fix options: FOR UPDATE (used above), or run with
--   SET TRANSACTION ISOLATION LEVEL REPEATABLE READ / SERIALIZABLE
-- where the second buyer gets "could not serialize access due to concurrent update".
