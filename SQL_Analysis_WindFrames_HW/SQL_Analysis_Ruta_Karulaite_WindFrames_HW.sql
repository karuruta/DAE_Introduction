-- EPAM Data Analytics Engineering | Window Frames | Ruta Karulaite
-- PostgreSQL 11+; run the read-only queries in the database restored from sh.backup.

-- Task 1. Annual sales and channel share by region.
-- Keep 1998 in the input so the first reported year (1999) has a comparison.
-- The full-partition frame gives all channels the same region/year denominator.
-- An integer RANGE frame exactly one year back avoids comparing with an older
-- available row when a channel has no sales record for the previous year.
WITH annual_sales AS (
    SELECT co.country_region,
           EXTRACT(YEAR FROM s.time_id)::integer AS calendar_year,
           s.channel_id,
           SUM(s.amount_sold::numeric) AS amount_sold
    FROM sh.sales AS s
    JOIN sh.customers AS c ON c.cust_id = s.cust_id
    JOIN sh.countries AS co ON co.country_id = c.country_id
    WHERE co.country_region IN ('Americas', 'Asia', 'Europe')
      AND s.time_id >= DATE '1998-01-01'
      AND s.time_id <  DATE '2002-01-01'
    GROUP BY co.country_region, EXTRACT(YEAR FROM s.time_id)::integer, s.channel_id
),
channel_shares AS (
    SELECT annual_sales.*,
           100.0 * amount_sold / NULLIF(SUM(amount_sold) OVER (
               PARTITION BY country_region, calendar_year
               ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
           ), 0) AS channel_pct
    FROM annual_sales
),
year_comparison AS (
    SELECT channel_shares.*,
           MAX(channel_pct) OVER (
               PARTITION BY country_region, channel_id
               ORDER BY calendar_year
               RANGE BETWEEN 1 PRECEDING AND 1 PRECEDING
           ) AS prior_channel_pct
    FROM channel_shares
)
SELECT yc.country_region,
       yc.calendar_year,
       ch.channel_desc,
       ROUND(yc.amount_sold, 2) AS "AMOUNT_SOLD",
       ROUND(yc.channel_pct, 2) || '%' AS "% BY CHANNELS",
       ROUND(yc.prior_channel_pct, 2) || '%' AS "% PREVIOUS PERIOD",
       ROUND(yc.channel_pct - yc.prior_channel_pct, 2) || '%' AS "% DIFF"
FROM year_comparison AS yc
JOIN sh.channels AS ch ON ch.channel_id = yc.channel_id
WHERE yc.calendar_year BETWEEN 1999 AND 2001
ORDER BY yc.country_region, yc.calendar_year, ch.channel_desc;

-- Task 2. Daily sales for calendar weeks 49 through 51 of 1999.
-- Keep calendar days in the window, but let AVG skip days without sales.
-- Include two extra days on each side before calculating the averages.
WITH report_bounds AS (
    SELECT MIN(t.time_id) AS first_day,
           MAX(t.time_id) AS last_day
    FROM sh.times AS t
    WHERE t.calendar_year = 1999
      AND t.calendar_week_number BETWEEN 49 AND 51
),
daily_sales AS (
    SELECT s.time_id,
           SUM(s.amount_sold::numeric) AS amount_sold
    FROM sh.sales AS s
    CROSS JOIN report_bounds AS b
    WHERE s.time_id BETWEEN b.first_day - 2 AND b.last_day + 2
    GROUP BY s.time_id
),
calendar_sales AS (
    SELECT t.time_id,
           t.day_name,
           t.calendar_year,
           t.calendar_week_number,
           t.week_ending_day,
           ds.amount_sold
    FROM sh.times AS t
    CROSS JOIN report_bounds AS b
    LEFT JOIN daily_sales AS ds ON ds.time_id = t.time_id
    WHERE t.time_id BETWEEN b.first_day - 2 AND b.last_day + 2
),
sales_metrics AS (
    SELECT time_id,
           day_name,
           calendar_year,
           calendar_week_number,
           amount_sold,
           SUM(amount_sold) OVER (
               PARTITION BY week_ending_day ORDER BY time_id
               ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
           ) AS cum_sum,
           -- Monday uses Sat/Sun/Mon/Tue; Friday uses Thu/Fri/Sat/Sun.
           -- Other days use the previous, current, and following dates.
           CASE TRIM(day_name)
               WHEN 'Monday' THEN AVG(amount_sold) OVER monday_frame
               WHEN 'Friday' THEN AVG(amount_sold) OVER friday_frame
               ELSE AVG(amount_sold) OVER regular_frame
           END AS centered_3_day_avg
    FROM calendar_sales
    WINDOW monday_frame AS (
               ORDER BY time_id ROWS BETWEEN 2 PRECEDING AND 1 FOLLOWING
           ),
           friday_frame AS (
               ORDER BY time_id ROWS BETWEEN 1 PRECEDING AND 2 FOLLOWING
           ),
           regular_frame AS (
               ORDER BY time_id ROWS BETWEEN 1 PRECEDING AND 1 FOLLOWING
           )
)
SELECT sm.calendar_week_number,
       sm.time_id,
       TRIM(sm.day_name) AS day_name,
       ROUND(COALESCE(sm.amount_sold, 0), 2) AS "AMOUNT_SOLD",
       ROUND(COALESCE(sm.cum_sum, 0), 2) AS "CUM_SUM",
       ROUND(sm.centered_3_day_avg, 2) AS "CENTERED_3_DAY_AVG"
FROM sales_metrics AS sm
WHERE sm.calendar_year = 1999
  AND sm.calendar_week_number BETWEEN 49 AND 51
ORDER BY sm.time_id;

-- Task 3. Compare three frame modes at one row per sales day and channel.
-- Include late November so early December reports can use earlier sales.
WITH daily_channel_sales AS (
    SELECT s.time_id::date AS sales_day,
           s.channel_id,
           SUM(s.amount_sold::numeric) AS daily_sales
    FROM sh.sales AS s
    WHERE s.time_id >= DATE '1999-11-01'
      AND s.time_id <  DATE '2000-01-01'
    GROUP BY s.time_id::date, s.channel_id
),
frame_examples AS (
    SELECT sales_day,
           channel_id,
           daily_sales,
           -- RANGE uses calendar distance: today and up to six days back.
           -- A missing date does not bring an older date into the frame.
           SUM(daily_sales) OVER (
               PARTITION BY channel_id ORDER BY sales_day::timestamp
               RANGE BETWEEN INTERVAL '6 days' PRECEDING AND CURRENT ROW
           ) AS trailing_7_calendar_day_sales,
           -- ROWS counts observations: the current and two preceding rows
           -- for this channel, even if those dates are not consecutive.
           AVG(daily_sales) OVER (
               PARTITION BY channel_id ORDER BY sales_day
               ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
           ) AS avg_last_3_sales_days,
           -- GROUPS counts distinct dates: all channels on the current and
           -- previous observed sales dates belong to the same two-day frame.
           SUM(daily_sales) OVER (
               ORDER BY sales_day
               GROUPS BETWEEN 1 PRECEDING AND CURRENT ROW
           ) AS all_channels_last_2_sales_days
    FROM daily_channel_sales
)
SELECT fe.sales_day,
       ch.channel_desc,
       ROUND(fe.daily_sales, 2) AS daily_sales,
       ROUND(fe.trailing_7_calendar_day_sales, 2) AS trailing_7_calendar_day_sales,
       ROUND(fe.avg_last_3_sales_days, 2) AS avg_last_3_sales_days,
       ROUND(fe.all_channels_last_2_sales_days, 2) AS all_channels_last_2_sales_days
FROM frame_examples AS fe
JOIN sh.channels AS ch ON ch.channel_id = fe.channel_id
WHERE fe.sales_day >= DATE '1999-12-01'
ORDER BY fe.sales_day, ch.channel_desc;
