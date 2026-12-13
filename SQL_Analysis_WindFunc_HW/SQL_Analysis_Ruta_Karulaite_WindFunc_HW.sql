-- EPAM Data Analytics Engineering | Window Functions | Ruta Karulaite
-- PostgreSQL: run in the database restored from sh.backup.
-- Each task is an independent, read-only query. No explicit window frames.

-- Task 1. Aggregate to one row per customer and channel before ranking.
-- The window total includes all customers in the channel before the top-five
-- filter is applied. Customer ID makes the ranking deterministic on ties.
WITH customer_sales AS (
    SELECT s.channel_id, s.cust_id, SUM(s.amount_sold::numeric) AS total_sales
    FROM sh.sales AS s
    GROUP BY s.channel_id, s.cust_id
),
ranked_customers AS (
    SELECT channel_id, cust_id, total_sales,
           SUM(total_sales) OVER (PARTITION BY channel_id) AS channel_sales,
           ROW_NUMBER() OVER (
               PARTITION BY channel_id ORDER BY total_sales DESC, cust_id
           ) AS sales_rank
    FROM customer_sales
)
SELECT ch.channel_desc, c.cust_last_name, c.cust_first_name,
       ROUND(rc.total_sales, 2) AS amount_sold,
       TO_CHAR(100 * rc.total_sales / NULLIF(rc.channel_sales, 0),
               'FM999999990.0000') || '%' AS sales_percentage
FROM ranked_customers AS rc
JOIN sh.channels AS ch ON ch.channel_id = rc.channel_id
JOIN sh.customers AS c ON c.cust_id = rc.cust_id
WHERE rc.sales_rank <= 5
ORDER BY ch.channel_desc, rc.sales_rank;

-- Task 2. First aggregate to one row per product and quarter. Add the report
-- total as a separate series of quarters so both levels can use the same pivot.
-- Window sums pivot the quarters and calculate YEAR_SUM without tablefunc.
-- Keep one row per series after the windows run; round only for display.
WITH product_quarters AS (
    SELECT p.prod_id, p.prod_name,
           EXTRACT(QUARTER FROM s.time_id)::integer AS quarter_no,
           SUM(s.amount_sold::numeric) AS quarter_sales
    FROM sh.sales AS s
    JOIN sh.products AS p ON p.prod_id = s.prod_id
    JOIN sh.customers AS c ON c.cust_id = s.cust_id
    JOIN sh.countries AS co ON co.country_id = c.country_id
    WHERE p.prod_category = 'Photo'
      AND co.country_region = 'Asia'
      AND s.time_id >= DATE '2000-01-01'
      AND s.time_id <  DATE '2001-01-01'
    GROUP BY p.prod_id, p.prod_name, EXTRACT(QUARTER FROM s.time_id)::integer
),
report_quarters AS (
    SELECT false AS is_total, prod_id, prod_name, quarter_no, quarter_sales
    FROM product_quarters

    UNION ALL

    SELECT true, NULL, 'REPORT TOTAL', quarter_no, SUM(quarter_sales)
    FROM product_quarters
    GROUP BY quarter_no
),
pivoted_sales AS (
    SELECT prod_id, prod_name,
           SUM(quarter_sales) FILTER (WHERE quarter_no = 1) OVER product_window AS q1,
           SUM(quarter_sales) FILTER (WHERE quarter_no = 2) OVER product_window AS q2,
           SUM(quarter_sales) FILTER (WHERE quarter_no = 3) OVER product_window AS q3,
           SUM(quarter_sales) FILTER (WHERE quarter_no = 4) OVER product_window AS q4,
           SUM(quarter_sales) OVER product_window AS year_sum,
           ROW_NUMBER() OVER (
               PARTITION BY is_total, prod_id ORDER BY quarter_no
           ) AS row_no
    FROM report_quarters
    WINDOW product_window AS (PARTITION BY is_total, prod_id)
)
SELECT prod_name AS product_name,
       ROUND(COALESCE(q1, 0), 2) AS q1,
       ROUND(COALESCE(q2, 0), 2) AS q2,
       ROUND(COALESCE(q3, 0), 2) AS q3,
       ROUND(COALESCE(q4, 0), 2) AS q4,
       ROUND(year_sum, 2) AS "YEAR_SUM"
FROM pivoted_sales
WHERE row_no = 1
ORDER BY "YEAR_SUM" DESC, product_name, prod_id NULLS FIRST;

-- Task 3. Rank customers separately for each channel and year.
-- Keep customers in the top 300 in all three years on the same channel.
-- Summing the qualifying annual totals includes purchases only on that channel
-- and only in the requested years. Use customer ID to break ranking ties.
WITH yearly_sales AS (
    SELECT s.channel_id, s.cust_id,
           EXTRACT(YEAR FROM s.time_id) AS sales_year,
           SUM(s.amount_sold::numeric) AS annual_sales
    FROM sh.sales AS s
    WHERE (s.time_id >= DATE '1998-01-01' AND s.time_id < DATE '2000-01-01')
       OR (s.time_id >= DATE '2001-01-01' AND s.time_id < DATE '2002-01-01')
    GROUP BY s.channel_id, s.cust_id, EXTRACT(YEAR FROM s.time_id)
),
ranked_customers AS (
    SELECT channel_id, cust_id, annual_sales,
           ROW_NUMBER() OVER (
               PARTITION BY channel_id, sales_year
               ORDER BY annual_sales DESC, cust_id
           ) AS sales_rank
    FROM yearly_sales
),
qualified_customers AS (
    SELECT channel_id, cust_id, SUM(annual_sales) AS total_sales
    FROM ranked_customers
    WHERE sales_rank <= 300
    GROUP BY channel_id, cust_id
    HAVING COUNT(*) = 3
)
SELECT ch.channel_desc, qc.cust_id, c.cust_last_name, c.cust_first_name,
       ROUND(qc.total_sales, 2) AS amount_sold
FROM qualified_customers AS qc
JOIN sh.channels AS ch ON ch.channel_id = qc.channel_id
JOIN sh.customers AS c ON c.cust_id = qc.cust_id
ORDER BY ch.channel_desc, qc.total_sales DESC, qc.cust_id;

-- Task 4. Aggregate by month, category and region to give the windows fewer
-- rows to process. Filtered window sums put both regional amounts on each row
-- of the month/category partition. DISTINCT then keeps one row per partition.
WITH regional_sales AS (
    SELECT DATE_TRUNC('month', s.time_id::timestamp)::date AS month_start,
           p.prod_category, co.country_region,
           SUM(s.amount_sold::numeric) AS region_sales
    FROM sh.sales AS s
    JOIN sh.products AS p ON p.prod_id = s.prod_id
    JOIN sh.customers AS c ON c.cust_id = s.cust_id
    JOIN sh.countries AS co ON co.country_id = c.country_id
    WHERE s.time_id >= DATE '2000-01-01'
      AND s.time_id <  DATE '2000-04-01'
      AND co.country_region IN ('Americas', 'Europe')
    GROUP BY DATE_TRUNC('month', s.time_id::timestamp)::date,
             p.prod_category, co.country_region
)
SELECT DISTINCT TO_CHAR(month_start, 'YYYY-MM') AS calendar_month_desc,
       prod_category,
       ROUND(COALESCE(
           SUM(region_sales) FILTER (WHERE country_region = 'Americas') OVER month_category, 0
       ), 2) AS americas_sales,
       ROUND(COALESCE(
           SUM(region_sales) FILTER (WHERE country_region = 'Europe') OVER month_category, 0
       ), 2) AS europe_sales
FROM regional_sales
WINDOW month_category AS (PARTITION BY month_start, prod_category)
ORDER BY calendar_month_desc, prod_category;
