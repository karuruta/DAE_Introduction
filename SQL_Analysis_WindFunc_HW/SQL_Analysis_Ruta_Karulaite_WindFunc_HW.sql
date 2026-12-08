-- EPAM Data Analytics Engineering | Window Functions | Ruta Karulaite
-- PostgreSQL: run in the database restored from sh.backup.
-- Each task is an independent, read-only query. No explicit window frames.

-- Task 1. Aggregate to one row per customer and channel before ranking.
-- SUM OVER uses all customers in the channel; filtering it later keeps the
-- denominator independent of the top-five cutoff. Customer ID breaks ties.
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

-- Task 2. Use conditional aggregation as a pivot for the four known
-- quarters instead of requiring a tablefunc extension for crosstab().
-- The year total is summed before rounding; a missing quarter is zero.
WITH photo_sales AS (
    SELECT p.prod_id, p.prod_name,
           EXTRACT(QUARTER FROM s.time_id) AS quarter_no,
           s.amount_sold::numeric AS amount_sold
    FROM sh.sales AS s
    JOIN sh.products AS p ON p.prod_id = s.prod_id
    JOIN sh.customers AS c ON c.cust_id = s.cust_id
    JOIN sh.countries AS co ON co.country_id = c.country_id
    WHERE p.prod_category = 'Photo'
      AND co.country_region = 'Asia'
      AND s.time_id >= DATE '2000-01-01'
      AND s.time_id <  DATE '2001-01-01'
)
SELECT prod_name AS product_name,
       ROUND(COALESCE(SUM(amount_sold) FILTER (WHERE quarter_no = 1), 0), 2) AS q1,
       ROUND(COALESCE(SUM(amount_sold) FILTER (WHERE quarter_no = 2), 0), 2) AS q2,
       ROUND(COALESCE(SUM(amount_sold) FILTER (WHERE quarter_no = 3), 0), 2) AS q3,
       ROUND(COALESCE(SUM(amount_sold) FILTER (WHERE quarter_no = 4), 0), 2) AS q4,
       ROUND(SUM(amount_sold), 2) AS "YEAR_SUM"
FROM photo_sales
GROUP BY prod_id, prod_name
ORDER BY "YEAR_SUM" DESC, product_name, prod_id;

-- Task 3. Rank customers separately for each channel and year.
-- Keep customers in the top 300 in all three years on the SAME channel.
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

-- Task 4. Group to one row per month and product category; pivot the
-- customer's region into two measures so the regional totals are comparable.
-- An absent region in a represented month/category receives zero.
WITH regional_sales AS (
    SELECT TO_CHAR(s.time_id, 'YYYY-MM') AS calendar_month_desc,
           p.prod_category, co.country_region,
           s.amount_sold::numeric AS amount_sold
    FROM sh.sales AS s
    JOIN sh.products AS p ON p.prod_id = s.prod_id
    JOIN sh.customers AS c ON c.cust_id = s.cust_id
    JOIN sh.countries AS co ON co.country_id = c.country_id
    WHERE s.time_id >= DATE '2000-01-01'
      AND s.time_id <  DATE '2000-04-01'
      AND co.country_region IN ('Americas', 'Europe')
)
SELECT calendar_month_desc, prod_category,
       ROUND(COALESCE(SUM(amount_sold) FILTER (WHERE country_region = 'Americas'), 0), 2) AS americas_sales,
       ROUND(COALESCE(SUM(amount_sold) FILTER (WHERE country_region = 'Europe'), 0), 2) AS europe_sales
FROM regional_sales
GROUP BY calendar_month_desc, prod_category
ORDER BY calendar_month_desc, prod_category;
