/* =====================================================================
   ADBMS CCP  -  File 07: Analytical queries on the star schema
   Covers: Task 7
   Run on: database ecommerce_ccp, after file 06 (ETL loaded).
   ===================================================================== */

-- Q1: Monthly sales of each branch in 2026
-- Business question: how does each branch perform month by month?
SELECT d.month_no, d.month_name, b.branch_name,
       COUNT(DISTINCT f.order_id) AS orders,
       SUM(f.sales_amount)        AS sales_rs
FROM dw.fact_sales f
JOIN dw.dim_date   d ON d.date_key   = f.date_key
JOIN dw.dim_branch b ON b.branch_key = f.branch_key
WHERE d.year = 2026
GROUP BY d.month_no, d.month_name, b.branch_name
ORDER BY d.month_no, sales_rs DESC;

-- Q2: Revenue, profit and share of each product category
-- Business question: which categories bring the money and the profit?
SELECT p.category_name,
       SUM(f.quantity)     AS units_sold,
       SUM(f.sales_amount) AS revenue_rs,
       SUM(f.profit)       AS profit_rs,
       ROUND(100.0 * SUM(f.sales_amount) / SUM(SUM(f.sales_amount)) OVER (), 1) AS revenue_share_pct
FROM dw.fact_sales f
JOIN dw.dim_product p ON p.product_key = f.product_key
GROUP BY p.category_name
ORDER BY revenue_rs DESC;

-- Q3: Branch ranking for 2026 with growth over 2025 (Jan-Nov of both years,
--     so the comparison is fair: December 2026 has not happened yet)
-- Business question: which branch is best, and which is growing fastest?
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

-- Q4: Sale events vs normal days (seasonal effect)
-- Business question: how much bigger is a sale day than a normal day?
SELECT d.sale_event,
       COUNT(DISTINCT d.date_key)                               AS days,
       SUM(f.sales_amount)                                      AS total_sales_rs,
       ROUND(SUM(f.sales_amount) / COUNT(DISTINCT d.date_key))  AS avg_sales_per_day_rs
FROM dw.fact_sales f
JOIN dw.dim_date d ON d.date_key = f.date_key
GROUP BY d.sale_event
ORDER BY avg_sales_per_day_rs DESC;
