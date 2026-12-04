-- Olist delivery analysis (DuckDB)
-- Run 00_load_data.sql first, it also creates the helper views used here

-- Preview
SELECT * FROM customers LIMIT 5;
SELECT * FROM geolocation LIMIT 5;
SELECT * FROM order_items LIMIT 5;
SELECT * FROM order_payments LIMIT 5;
SELECT * FROM order_reviews LIMIT 5;
SELECT * FROM orders LIMIT 5;
SELECT * FROM products LIMIT 5;
SELECT * FROM sellers LIMIT 5;
SELECT * FROM category_translation LIMIT 5;


-- Q1: Rolling 30-day on-time rate + momentum
-- Result: 80–100 %, weak periods in Jan 2018 and Apr–May 2018
-- On-time = delivered on or before the estimated date (not OTIF, the data has no "in full" info)
WITH rolling AS (
    SELECT
        delivery_date,
        on_time_orders,
        orders,
        on_time_last_30_days,
        orders_last_30_days,
        ROUND(on_time_pct, 2) AS on_time_pct
    FROM daily_on_time
),
with_previous AS (
    SELECT
        *,
        LAG(on_time_pct) OVER (ORDER BY delivery_date) AS previous_on_time_pct
    FROM rolling
    WHERE orders_last_30_days >= 100  -- under 100 orders = noise at the data edges
)
SELECT
    delivery_date,
    previous_on_time_pct,
    on_time_pct - previous_on_time_pct AS momentum,
    on_time_orders,
    orders,
    on_time_last_30_days,
    orders_last_30_days,
    on_time_pct
FROM with_previous
ORDER BY momentum DESC NULLS LAST;


-- Q2: Seller handling time vs weight-class average (z-score)
-- Result: the slowest sellers are 8–15 days slower than their weight class
-- Handling time is per order, so in orders with several sellers every seller gets the same time
WITH order_lead_times AS (
    SELECT
        o.order_id,
        oi.seller_id,
        o.order_delivered_carrier_date::DATE  - o.order_purchase_timestamp::DATE     AS handling_days,
        o.order_delivered_customer_date::DATE - o.order_delivered_carrier_date::DATE AS transport_days,
        SUM(p.product_weight_g) AS weight_g
    FROM orders o
    JOIN order_items oi ON o.order_id = oi.order_id
    JOIN products p     ON oi.product_id = p.product_id
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
      AND o.order_delivered_carrier_date IS NOT NULL
      AND o.order_delivered_carrier_date::DATE  >= o.order_purchase_timestamp::DATE  -- 22 orders have
      AND o.order_delivered_customer_date::DATE >= o.order_delivered_carrier_date::DATE  -- impossible dates
    GROUP BY 1, 2, 3, 4
),
weight_classes AS (
    SELECT
        *,
        CASE WHEN weight_g < 500  THEN '1: <0.5 kg'
             WHEN weight_g < 1000 THEN '2: 0.5-0.99 kg'
             WHEN weight_g < 3000 THEN '3: 1-2.99 kg'
             WHEN weight_g < 6000 THEN '4: 3-5.99 kg'
             ELSE '5: 6+ kg'
        END AS weight_class
    FROM order_lead_times
),
normalized AS (
    SELECT
        seller_id,
        weight_class,
        handling_days,
        handling_days - AVG(handling_days) OVER (PARTITION BY weight_class) AS deviation_days,
        (handling_days - AVG(handling_days) OVER (PARTITION BY weight_class))
            / STDDEV(handling_days) OVER (PARTITION BY weight_class)        AS z_score
    FROM weight_classes
)
SELECT
    seller_id,
    ROUND(AVG(deviation_days), 2) AS avg_handling_deviation_days,
    ROUND(AVG(z_score), 2)        AS avg_z_score,
    COUNT(*)                      AS orders
FROM normalized
GROUP BY 1
HAVING COUNT(*) > 20
ORDER BY 2 DESC, 3 DESC;


-- Q2b: Late vs on-time orders: days at the seller vs in transport
-- Result: late orders +3 days at the seller, +20 days in transport
WITH lead_times AS (
    SELECT
        CASE WHEN o.order_delivered_customer_date::DATE > o.order_estimated_delivery_date::DATE
             THEN 'late' ELSE 'on time' END                                          AS delivery_status,
        o.order_delivered_carrier_date::DATE  - o.order_purchase_timestamp::DATE     AS handling_days,
        o.order_delivered_customer_date::DATE - o.order_delivered_carrier_date::DATE AS transport_days
    FROM orders o
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
      AND o.order_delivered_carrier_date IS NOT NULL
      AND o.order_delivered_carrier_date::DATE  >= o.order_purchase_timestamp::DATE
      AND o.order_delivered_customer_date::DATE >= o.order_delivered_carrier_date::DATE
)
SELECT
    delivery_status,
    COUNT(*)                         AS orders,
    ROUND(AVG(handling_days), 2)     AS avg_handling_days,
    ROUND(AVG(transport_days), 2)    AS avg_transport_days,
    MEDIAN(handling_days)            AS median_handling_days,
    MEDIAN(transport_days)           AS median_transport_days
FROM lead_times
GROUP BY 1
ORDER BY 1;


-- Q3: Review score by how late the order was
-- Result: 4.29 on time, 2.99 when 1–5 days late, ~1.7 after that
-- One review per order. 8 delivered orders without a delivery date are left out
WITH reviewed_orders AS (
    SELECT
        o.order_id,
        o.order_delivered_customer_date::DATE - o.order_estimated_delivery_date::DATE AS days_late,
        r.review_score
    FROM orders o
    JOIN reviews_per_order r ON o.order_id = r.order_id
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
),
bucketed AS (
    SELECT
        CASE WHEN days_late <= 0  THEN '1: on time'
             WHEN days_late <= 5  THEN '2: 1-5 days late'
             WHEN days_late <= 15 THEN '3: 6-15 days late'
             ELSE '4: 16+ days late'
        END AS delay_bucket,
        review_score
    FROM reviewed_orders
),
stats AS (
    SELECT
        delay_bucket,
        COUNT(*)            AS reviews,
        AVG(review_score)   AS avg_review,
        STDDEV(review_score) AS stddev_review,
        ROUND(100.0 * SUM(CASE WHEN review_score <= 2 THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_1_2_stars
    FROM bucketed
    GROUP BY 1
)
SELECT
    delay_bucket,
    reviews,
    ROUND(avg_review, 2) AS avg_review,
    pct_1_2_stars,
    ROUND(avg_review - 1.96 * stddev_review / SQRT(reviews), 2) AS ci_lower,
    ROUND(avg_review + 1.96 * stddev_review / SQRT(reviews), 2) AS ci_upper
FROM stats
ORDER BY 1;


-- Q4: How many sellers make 80 % of revenue (Pareto)
-- Result: 533 of 2,970 sellers (17.9 %)
SELECT
    SUM(CASE WHEN in_top_80 THEN 1 ELSE 0 END) AS sellers_in_top_80_pct,
    COUNT(*) AS all_sellers,
    ROUND(100.0 * SUM(CASE WHEN in_top_80 THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_of_sellers
FROM seller_revenue_pareto;


-- Q4b: How many sellers cause 80 % of late orders
-- Result: 398 of the 1,274 sellers that have late orders (31.2 %), 13.4 % of all 2,970 sellers
SELECT
    SUM(CASE WHEN in_top_80 THEN 1 ELSE 0 END) AS sellers_causing_80_pct_late,
    COUNT(*) AS sellers_with_late_orders,
    ROUND(100.0 * SUM(CASE WHEN in_top_80 THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_of_sellers
FROM seller_late_pareto;


-- Q4c: Overlap between the two groups
-- Result: 72 % of the late group are also top revenue sellers
WITH revenue_top_80 AS (
    SELECT seller FROM seller_revenue_pareto WHERE in_top_80
),
late_top_80 AS (
    SELECT seller FROM seller_late_pareto WHERE in_top_80
)
SELECT
    (SELECT COUNT(*) FROM revenue_top_80) AS sellers_in_revenue_80,
    (SELECT COUNT(*) FROM late_top_80)    AS sellers_in_late_80,
    COUNT(*)                              AS sellers_in_both,
    ROUND(100.0 * COUNT(*) / (SELECT COUNT(*) FROM late_top_80), 2) AS pct_of_late_group_in_revenue_group
FROM (
    SELECT seller FROM revenue_top_80
    INTERSECT
    SELECT seller FROM late_top_80
);


-- Q5: Days below the 3σ control limit (SPC)
-- Result: limit 81.5 %, only 14–24 Apr 2018 is below it
WITH limits AS (
    SELECT
        delivery_date,
        on_time_pct,
        AVG(on_time_pct)    OVER () AS avg_on_time_pct,
        STDDEV(on_time_pct) OVER () AS stddev_on_time_pct
    FROM daily_on_time
    WHERE orders_last_30_days >= 100  -- under 100 orders = noise at the data edges
)
SELECT
    delivery_date,
    ROUND(on_time_pct, 2) AS on_time_pct,
    ROUND(avg_on_time_pct - 3 * stddev_on_time_pct, 2) AS lower_control_limit  -- no upper limit, max is 100 %
FROM limits
WHERE on_time_pct < avg_on_time_pct - 3 * stddev_on_time_pct
ORDER BY delivery_date;


-- Q6: Promise buffer and on-time rate per state
-- Result: northern states ~97 % on time thanks to ~20-day buffers, Northeast worst (AL 78.6 %)
WITH buffers AS (
    SELECT
        c.customer_state AS state,
        o.order_estimated_delivery_date::DATE - o.order_delivered_customer_date::DATE AS buffer_days
    FROM orders o
    JOIN customers c ON c.customer_id = o.customer_id
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
)
SELECT
    state,
    COUNT(*)                     AS orders,
    ROUND(AVG(buffer_days), 2)    AS avg_buffer_days,
    ROUND(STDDEV(buffer_days), 2) AS stddev_buffer_days,
    ROUND(100.0 * SUM(CASE WHEN buffer_days >= 0 THEN 1 ELSE 0 END) / COUNT(*), 2) AS on_time_pct
FROM buffers
GROUP BY 1
ORDER BY on_time_pct DESC, avg_buffer_days;


-- Q7: Periods below the 2σ warning limit (gaps & islands)
-- Result: 13–20 Jan 2018 and 2 Apr – 7 May 2018 (36 days)
WITH limits AS (
    SELECT
        delivery_date,
        on_time_pct,
        AVG(on_time_pct)    OVER () AS avg_on_time_pct,
        STDDEV(on_time_pct) OVER () AS stddev_on_time_pct
    FROM daily_on_time
    WHERE orders_last_30_days >= 100
),
below_limit AS (
    SELECT
        delivery_date,
        on_time_pct,
        ROW_NUMBER() OVER (ORDER BY delivery_date) AS rn
    FROM limits
    WHERE on_time_pct < avg_on_time_pct - 2 * stddev_on_time_pct
),
islands AS (
    SELECT
        (delivery_date - INTERVAL (rn) DAY)::DATE AS island_key,
        delivery_date,
        on_time_pct
    FROM below_limit
)
SELECT
    MIN(delivery_date)         AS period_start,
    MAX(delivery_date)         AS period_end,
    COUNT(*)                   AS days,
    ROUND(MIN(on_time_pct), 2) AS worst_on_time_pct
FROM islands
GROUP BY island_key
ORDER BY period_start;


-- Q8.1: Repeat customers
-- Result: 2,801 of 93,358 customers (3.0 %). Only 2,015 (2.2 %) ordered again on another day,
-- the rest are several orders made on the same day (often split into separate orders at checkout)
WITH orders_per_customer AS (
    SELECT
        c.customer_unique_id,
        COUNT(o.order_id)                                AS orders,
        COUNT(DISTINCT o.order_purchase_timestamp::DATE) AS order_days
    FROM orders o
    JOIN customers c ON o.customer_id = c.customer_id
    WHERE o.order_status = 'delivered'
    GROUP BY 1
)
SELECT
    SUM(CASE WHEN orders > 1 THEN 1 ELSE 0 END)     AS repeat_customers,
    SUM(CASE WHEN order_days > 1 THEN 1 ELSE 0 END) AS repeat_customers_other_day,
    COUNT(*)                                        AS all_customers,
    ROUND(100.0 * SUM(CASE WHEN orders > 1 THEN 1 ELSE 0 END) / COUNT(*), 2)     AS repeat_rate_pct,
    ROUND(100.0 * SUM(CASE WHEN order_days > 1 THEN 1 ELSE 0 END) / COUNT(*), 2) AS repeat_rate_other_day_pct,
    MAX(orders)                                     AS max_orders_per_customer
FROM orders_per_customer;


-- Q8.2: Time to second order and value change
-- Result: 30 % of second orders are on the same day as the first one. Median value change is about 0 % in every group
-- Median is used for the % change, the average is pulled up by small first orders
WITH order_values AS (
    SELECT
        o.order_id,
        o.customer_id,
        o.order_purchase_timestamp AS purchase_ts,
        SUM(op.payment_value)      AS order_value
    FROM orders o
    JOIN order_payments op ON o.order_id = op.order_id
    WHERE o.order_status = 'delivered'
    GROUP BY 1, 2, 3
),
numbered AS (
    SELECT
        c.customer_unique_id,
        v.purchase_ts,
        v.order_value,
        ROW_NUMBER() OVER (PARTITION BY c.customer_unique_id ORDER BY v.purchase_ts, v.order_id) AS order_number
    FROM order_values v
    JOIN customers c ON v.customer_id = c.customer_id
),
with_previous AS (
    SELECT
        *,
        LAG(purchase_ts) OVER (PARTITION BY customer_unique_id ORDER BY order_number) AS first_purchase_ts,
        LAG(order_value) OVER (PARTITION BY customer_unique_id ORDER BY order_number) AS first_order_value
    FROM numbered
),
second_orders AS (
    SELECT
        purchase_ts::DATE - first_purchase_ts::DATE AS days_between,
        order_value,
        first_order_value
    FROM with_previous
    WHERE order_number = 2
)
SELECT
    CASE WHEN days_between = 0  THEN '0: same day'
         WHEN days_between <= 7  THEN '1: 1-7 days'
         WHEN days_between <= 30 THEN '2: 8-30 days'
         WHEN days_between <= 90 THEN '3: 31-90 days'
         ELSE '4: 90+ days'
    END AS time_to_second_order,
    COUNT(*) AS second_orders,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct,
    ROUND(AVG(order_value - first_order_value), 2) AS avg_value_change,
    ROUND(MEDIAN(100.0 * (order_value - first_order_value) / NULLIF(first_order_value, 0)), 2) AS median_value_change_pct,
    ROUND(100.0 * SUM(CASE WHEN order_value > first_order_value THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_second_bigger
FROM second_orders
GROUP BY 1
ORDER BY 1;


-- Q8.3: Categories bought together (self-join)
-- Result: bed_bath_table + furniture_decor is the most common pair (70 orders)
WITH order_categories AS (
    SELECT
        oi.order_id,
        p.product_category_name
    FROM order_items oi
    JOIN products p ON oi.product_id = p.product_id
    WHERE p.product_category_name IS NOT NULL
)
SELECT
    ta.product_category_name_english AS category_a,
    tb.product_category_name_english AS category_b,
    COUNT(DISTINCT a.order_id)       AS orders
FROM order_categories a
JOIN order_categories b
  ON a.order_id = b.order_id
 AND a.product_category_name < b.product_category_name
JOIN category_translation ta ON a.product_category_name = ta.product_category_name
JOIN category_translation tb ON b.product_category_name = tb.product_category_name
GROUP BY 1, 2
HAVING COUNT(DISTINCT a.order_id) > 10
ORDER BY 3 DESC;


-- Q9: Risk sellers (>20 % of orders late)
-- Sellers with more than 10 orders (seller_stats view). Bad review = late order with 1–2 stars

-- Q9.1: Risk sellers vs others
-- Result: 1.7 % of revenue but 4.2 % of late orders
WITH groups AS (
    SELECT
        CASE WHEN 100.0 * late_orders / orders > 20 THEN 'risk seller' ELSE 'other' END AS seller_group,
        COUNT(*)              AS sellers,
        SUM(revenue)          AS revenue,
        SUM(late_orders)      AS late_orders,
        SUM(late_bad_reviews) AS late_bad_reviews,
        100.0 * SUM(revenue)          / SUM(SUM(revenue))          OVER () AS pct_revenue,
        100.0 * SUM(late_orders)      / SUM(SUM(late_orders))      OVER () AS pct_late,
        100.0 * SUM(late_bad_reviews) / SUM(SUM(late_bad_reviews)) OVER () AS pct_bad_reviews
    FROM seller_stats
    GROUP BY 1
)
SELECT
    seller_group,
    sellers,
    ROUND(revenue, 2)         AS revenue,
    late_orders,
    late_bad_reviews,
    ROUND(pct_revenue, 2)     AS pct_revenue,
    ROUND(pct_late, 2)        AS pct_late,
    ROUND(pct_bad_reviews, 2) AS pct_bad_reviews,
    ROUND(pct_late / pct_revenue, 2)        AS late_to_revenue_ratio,
    ROUND(pct_bad_reviews / pct_revenue, 2) AS bad_review_to_revenue_ratio
FROM groups
ORDER BY 1 DESC;


-- Q9.2: What if risk sellers are removed (10 / 20 / 30 % thresholds)
-- Result: at 20 % only ~4 % of late orders go away (~800 BRL lost per avoided late order).
-- At 10 % a third of late orders go away, but 17.5 % of revenue is lost (~1,040 BRL per avoided late order)
-- Assumes their revenue is lost completely
WITH thresholds AS (
    SELECT * FROM (VALUES (10), (20), (30)) t(threshold_pct)
),
scenarios AS (
    SELECT
        t.threshold_pct,
        SUM(CASE WHEN 100.0 * s.late_orders / s.orders > t.threshold_pct THEN 1 ELSE 0 END)                  AS risk_sellers,
        SUM(CASE WHEN 100.0 * s.late_orders / s.orders > t.threshold_pct THEN s.revenue ELSE 0 END)          AS revenue_lost,
        SUM(CASE WHEN 100.0 * s.late_orders / s.orders > t.threshold_pct THEN s.late_orders ELSE 0 END)      AS late_avoided,
        SUM(CASE WHEN 100.0 * s.late_orders / s.orders > t.threshold_pct THEN s.late_bad_reviews ELSE 0 END) AS bad_reviews_avoided,
        SUM(s.revenue)          AS total_revenue,
        SUM(s.late_orders)      AS total_late,
        SUM(s.late_bad_reviews) AS total_bad_reviews
    FROM thresholds t
    CROSS JOIN seller_stats s
    GROUP BY 1
)
SELECT
    threshold_pct,
    risk_sellers,
    ROUND(revenue_lost, 0)                               AS revenue_lost,
    ROUND(100.0 * revenue_lost / total_revenue, 2)       AS pct_revenue_lost,
    late_avoided,
    ROUND(100.0 * late_avoided / total_late, 2)          AS pct_late_avoided,
    bad_reviews_avoided,
    ROUND(100.0 * bad_reviews_avoided / total_bad_reviews, 2) AS pct_bad_reviews_avoided,
    ROUND(revenue_lost / NULLIF(late_avoided, 0), 0)     AS revenue_lost_per_late_avoided
FROM scenarios
ORDER BY threshold_pct;
