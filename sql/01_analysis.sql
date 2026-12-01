/* ============================================================
   OLIST E-COMMERCE — SQL ANALYSIS (supply chain & customers)
   Engine: DuckDB (olist.duckdb)
   Tables: orders, order_items, order_payments, order_reviews,
           customers, sellers, products, geolocation, category_translation
   Note:   "OTIF" here = on-time rate (delivered <= estimated date).
           The data has no "in full" information.
   ============================================================ */

-- Data preview
SELECT * FROM customers LIMIT 5;
SELECT * FROM geolocation LIMIT 5;
SELECT * FROM order_items LIMIT 5;
SELECT * FROM order_payments LIMIT 5;
SELECT * FROM order_reviews LIMIT 5;
SELECT * FROM orders LIMIT 5;
SELECT * FROM products LIMIT 5;
SELECT * FROM sellers LIMIT 5;
SELECT * FROM category_translation LIMIT 5;


-- Q1 — Rolling 30-day OTIF + momentum
-- FINDING: Rolling OTIF ranges ~80–100 %. Biggest daily gains (~+0.8–0.9 pp) are recoveries
--   from the weak periods in Jan 2018 and Apr–May 2018 (see Q7).
-- RANGE window = 30 calendar days. ROWS would span >30 days, since some days have no deliveries.
WITH daily AS (
    SELECT
        o.order_delivered_customer_date::DATE AS delivery_date,
        SUM(CASE WHEN o.order_estimated_delivery_date::DATE - o.order_delivered_customer_date::DATE >= 0
                 THEN 1 ELSE 0 END) AS delivery_on_time,
        COUNT(*) AS count_of_orders
    FROM orders o
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL  -- exclude orders with no delivery date
    GROUP BY 1
),
rolling AS (
    SELECT
        delivery_date,
        delivery_on_time,
        count_of_orders,
        SUM(delivery_on_time) OVER w30 AS on_time_last_30_days,
        SUM(count_of_orders)  OVER w30 AS orders_last_30_days,
        ROUND(100.0 * SUM(delivery_on_time) OVER w30 / SUM(count_of_orders) OVER w30, 2) AS otif_pct
    FROM daily
    WINDOW w30 AS (ORDER BY delivery_date RANGE BETWEEN INTERVAL 29 DAY PRECEDING AND CURRENT ROW)
),
with_previous AS (
    SELECT
        *,
        LAG(otif_pct) OVER (ORDER BY delivery_date) AS previous_otif_pct
    FROM rolling
    WHERE orders_last_30_days >= 100  -- drop low-volume windows at the data edges: noise
)
SELECT
    delivery_date,
    previous_otif_pct,
    otif_pct - previous_otif_pct AS momentum,
    delivery_on_time,
    count_of_orders,
    on_time_last_30_days,
    orders_last_30_days,
    otif_pct
FROM with_previous
ORDER BY momentum DESC NULLS LAST;


-- Q2 — Seller handling time, controlled for weight (z-score within weight class)
-- FINDING: 785 sellers have >20 orders. The slowest hand orders to the carrier 8–15 days slower
--   than their weight-class average (z-score 2–4). These are seller-specific problems (see Q2b for the big picture).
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
      AND o.order_delivered_carrier_date::DATE  >= o.order_purchase_timestamp::DATE      -- 22 orders have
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


-- Q2b — Where do late orders lose time: seller handling or transport?
-- FINDING: Late orders spend ~3 more days with the seller (6.0 vs 3.0) but ~20 more days in transport
--   (27.9 vs 7.9) than on-time orders. Transport is the main bottleneck; slow sellers (Q2) are secondary.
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


-- Q3 — Impact of late delivery on customer satisfaction
-- FINDING: On-time orders average 4.29 (9 % are 1–2 stars). 1–5 days late drops it to 2.99 (41 % bad);
--   6+ days late ~1.7–1.8 (78 % bad). CIs don't overlap -> significant. The drop starts on day one.
-- 99,992 orders vs 99,224 reviews (<1 % missing) -> INNER JOIN is fine.
-- Excludes 8 'delivered' orders with no delivery date (they fell into the 16+ bucket via ELSE).
-- One review per order (547 orders have several), same as Q9.
WITH reviews_per_order AS (
    SELECT order_id, MIN(review_score) AS review_score
    FROM order_reviews
    GROUP BY 1
),
reviewed_orders AS (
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


-- Q4 — Pareto concentration: what share of sellers drives 80 % of revenue?
-- FINDING: 533 of 2,970 sellers (17.9 %) drive 80 % of revenue (delivered orders). Late orders are more spread out:
--   398 of 1,274 sellers (31.2 %) cause 80 % of them. 72 % of that late group is also in the revenue group,
--   so lateness comes mostly from big sellers by volume. Removing sellers is not the fix.
-- seller is the tie-breaker in every ORDER BY: ties make a cumulative SUM non-deterministic.
WITH revenue_per_seller AS (
    SELECT
        oi.seller_id AS seller,
        SUM(oi.price) AS revenue
    FROM order_items oi
    JOIN orders o ON oi.order_id = o.order_id
    WHERE o.order_status = 'delivered'  -- same scope as the late-order analysis
    GROUP BY 1
),
cumulative AS (
    SELECT
        seller,
        revenue,
        100.0 * SUM(revenue) OVER (ORDER BY revenue DESC, seller) / SUM(revenue) OVER () AS cumulative_pct
    FROM revenue_per_seller
),
with_previous AS (
    SELECT
        *,
        LAG(cumulative_pct) OVER (ORDER BY revenue DESC, seller) AS previous_pct
    FROM cumulative
)
SELECT
    SUM(CASE WHEN previous_pct < 80 OR previous_pct IS NULL THEN 1 ELSE 0 END) AS sellers_in_top_80_pct,
    COUNT(*) AS all_sellers,
    ROUND(100.0 * SUM(CASE WHEN previous_pct < 80 OR previous_pct IS NULL THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_of_sellers
FROM with_previous;


-- Q4b — What share of sellers causes 80 % of late orders?
WITH late_per_seller AS (
    SELECT
        oi.seller_id AS seller,
        COUNT(DISTINCT o.order_id) AS late_orders
    FROM orders o
    JOIN order_items oi ON o.order_id = oi.order_id
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date::DATE > o.order_estimated_delivery_date::DATE
    GROUP BY 1
),
cumulative AS (
    SELECT
        seller,
        late_orders,
        100.0 * SUM(late_orders) OVER (ORDER BY late_orders DESC, seller) / SUM(late_orders) OVER () AS cumulative_pct
    FROM late_per_seller
),
with_previous AS (
    SELECT
        *,
        LAG(cumulative_pct) OVER (ORDER BY late_orders DESC, seller) AS previous_pct
    FROM cumulative
)
SELECT
    SUM(CASE WHEN previous_pct < 80 OR previous_pct IS NULL THEN 1 ELSE 0 END) AS sellers_causing_80_pct_late,
    COUNT(*) AS sellers_with_late_orders,
    ROUND(100.0 * SUM(CASE WHEN previous_pct < 80 OR previous_pct IS NULL THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_of_sellers
FROM with_previous;


-- Q4c — Are they the same sellers?
WITH revenue_per_seller AS (
    SELECT oi.seller_id AS seller, SUM(oi.price) AS revenue
    FROM order_items oi
    JOIN orders o ON oi.order_id = o.order_id
    WHERE o.order_status = 'delivered'
    GROUP BY 1
),
revenue_cumulative AS (
    SELECT
        seller,
        revenue,
        100.0 * SUM(revenue) OVER (ORDER BY revenue DESC, seller) / SUM(revenue) OVER () AS cumulative_pct
    FROM revenue_per_seller
),
revenue_top_80 AS (
    SELECT seller
    FROM (
        SELECT seller, LAG(cumulative_pct) OVER (ORDER BY revenue DESC, seller) AS previous_pct
        FROM revenue_cumulative
    )
    WHERE previous_pct < 80 OR previous_pct IS NULL
),
late_per_seller AS (
    SELECT oi.seller_id AS seller, COUNT(DISTINCT o.order_id) AS late_orders
    FROM orders o
    JOIN order_items oi ON o.order_id = oi.order_id
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date::DATE > o.order_estimated_delivery_date::DATE
    GROUP BY 1
),
late_cumulative AS (
    SELECT
        seller,
        late_orders,
        100.0 * SUM(late_orders) OVER (ORDER BY late_orders DESC, seller) / SUM(late_orders) OVER () AS cumulative_pct
    FROM late_per_seller
),
late_top_80 AS (
    SELECT seller
    FROM (
        SELECT seller, LAG(cumulative_pct) OVER (ORDER BY late_orders DESC, seller) AS previous_pct
        FROM late_cumulative
    )
    WHERE previous_pct < 80 OR previous_pct IS NULL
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


-- Q5 — OTIF statistical process control (SPC)
-- FINDING: LCL (3σ) = 81.5 %. Only 14–24 Apr 2018 falls below it (low 80.45 %): a real special cause.
-- 3σ = out-of-control points. Q7 uses 2σ (warning zone) to show broader periods of decline.
WITH daily AS (
    SELECT
        o.order_delivered_customer_date::DATE AS delivery_date,
        SUM(CASE WHEN o.order_estimated_delivery_date::DATE - o.order_delivered_customer_date::DATE >= 0
                 THEN 1 ELSE 0 END) AS delivery_on_time,
        COUNT(*) AS count_of_orders
    FROM orders o
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
    GROUP BY 1
),
rolling AS (
    SELECT
        delivery_date,
        100.0 * SUM(delivery_on_time) OVER w30 / SUM(count_of_orders) OVER w30 AS otif_pct,
        SUM(count_of_orders) OVER w30 AS orders_last_30_days
    FROM daily
    WINDOW w30 AS (ORDER BY delivery_date RANGE BETWEEN INTERVAL 29 DAY PRECEDING AND CURRENT ROW)
),
limits AS (
    SELECT
        delivery_date,
        otif_pct,
        AVG(otif_pct)    OVER () AS avg_otif_pct,
        STDDEV(otif_pct) OVER () AS stddev_otif_pct
    FROM rolling
    WHERE orders_last_30_days >= 100  -- low-volume edge windows inflated the stddev
)
SELECT
    delivery_date,
    ROUND(otif_pct, 2) AS otif_pct,
    ROUND(avg_otif_pct - 3 * stddev_otif_pct, 2) AS lower_control_limit  -- no UCL: OTIF is capped at 100 %
FROM limits
WHERE otif_pct < avg_otif_pct - 3 * stddev_otif_pct
ORDER BY delivery_date;


-- Q6 — Are delivery promises honest or padded? (per state)
-- FINDING: Promises are padded everywhere (9–21 days early on average). North (AM, RO, AP, AC) has ~97 % OTIF
--   but ~20-day buffers: OTIF is bought with long promises. Northeast (AL 78.6 %, MA 82.6 %, SE 84.8 %)
--   is worst despite 9–10-day buffers, with high spread (13–18 days) -> the issue is predictability.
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
    ROUND(100.0 * SUM(CASE WHEN buffer_days >= 0 THEN 1 ELSE 0 END) / COUNT(*), 2) AS otif_pct
FROM buffers
GROUP BY 1
ORDER BY otif_pct DESC, avg_buffer_days;


-- Q7 — Every continuous period where rolling OTIF was below the LCL (gaps & islands), LCL = mean - 2σ
-- FINDING: Two weak periods (LCL 85.9 %): 13–20 Jan 2018 (8 days, low 85.2 %) and
--   2 Apr–7 May 2018 (36 days, low 80.45 %). Spring 2018 is the worst disruption in the data.
WITH daily AS (
    SELECT
        o.order_delivered_customer_date::DATE AS delivery_date,
        SUM(CASE WHEN o.order_estimated_delivery_date::DATE - o.order_delivered_customer_date::DATE >= 0
                 THEN 1 ELSE 0 END) AS delivery_on_time,
        COUNT(*) AS count_of_orders
    FROM orders o
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
    GROUP BY 1
),
rolling AS (
    SELECT
        delivery_date,
        100.0 * SUM(delivery_on_time) OVER w30 / SUM(count_of_orders) OVER w30 AS otif_pct,
        SUM(count_of_orders) OVER w30 AS orders_last_30_days
    FROM daily
    WINDOW w30 AS (ORDER BY delivery_date RANGE BETWEEN INTERVAL 29 DAY PRECEDING AND CURRENT ROW)
),
limits AS (
    SELECT
        delivery_date,
        otif_pct,
        AVG(otif_pct)    OVER () AS avg_otif_pct,
        STDDEV(otif_pct) OVER () AS stddev_otif_pct
    FROM rolling
    WHERE orders_last_30_days >= 100
),
below_lcl AS (
    SELECT
        delivery_date,
        otif_pct,
        ROW_NUMBER() OVER (ORDER BY delivery_date) AS rn
    FROM limits
    WHERE otif_pct < avg_otif_pct - 2 * stddev_otif_pct
),
islands AS (
    SELECT
        (delivery_date - INTERVAL (rn) DAY)::DATE AS island_key,
        delivery_date,
        otif_pct
    FROM below_lcl
)
SELECT
    MIN(delivery_date)      AS period_start,
    MAX(delivery_date)      AS period_end,
    COUNT(*)                AS days,
    ROUND(MIN(otif_pct), 2) AS worst_otif_pct
FROM islands
GROUP BY island_key
ORDER BY period_start;


-- Q8.1 — How many customers buy a second time?
-- FINDING: Only 2,801 of 93,358 customers (3.0 %) have more than one delivered order. Retention is very weak.
WITH orders_per_customer AS (
    SELECT
        c.customer_unique_id,
        COUNT(o.order_id) AS orders
    FROM orders o
    JOIN customers c ON o.customer_id = c.customer_id
    WHERE o.order_status = 'delivered'
    GROUP BY 1
)
SELECT
    SUM(CASE WHEN orders > 1 THEN 1 ELSE 0 END) AS repeat_customers,
    COUNT(*)                                    AS all_customers,
    ROUND(100.0 * SUM(CASE WHEN orders > 1 THEN 1 ELSE 0 END) / COUNT(*), 2) AS repeat_rate_pct,
    MAX(orders)                                 AS max_orders_per_customer
FROM orders_per_customer;


-- Q8.2 — How soon is the second order, and is it bigger or smaller than the first?
-- FINDING: 37 % of second orders come within a week (likely top-ups), 32 % after 90+ days.
--   Value is about the same (-5…+5 BRL avg), ~half are bigger. Avg % change (+40–64 %) is skewed by small first orders.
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
    CASE WHEN days_between <= 7  THEN '1: 0-7 days'
         WHEN days_between <= 30 THEN '2: 8-30 days'
         WHEN days_between <= 90 THEN '3: 31-90 days'
         ELSE '4: 90+ days'
    END AS time_to_second_order,
    COUNT(*) AS second_orders,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct,
    ROUND(AVG(order_value - first_order_value), 2) AS avg_value_change,
    ROUND(AVG(100.0 * (order_value - first_order_value) / NULLIF(first_order_value, 0)), 2) AS avg_value_change_pct,
    ROUND(100.0 * SUM(CASE WHEN order_value > first_order_value THEN 1 ELSE 0 END) / COUNT(*), 2) AS pct_second_bigger
FROM second_orders
GROUP BY 1
ORDER BY 1;


-- Q8.3 — Market basket (self-join): which categories are bought together most?
-- FINDING: Cross-category baskets are rare (only 16 pairs in >10 orders). Top pair: bed_bath_table +
--   furniture_decor (70 orders). Home decor categories are a natural cross-sell bundle.
-- COUNT(DISTINCT order_id): COUNT(*) counted every item pair and inflated multi-item orders.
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
HAVING COUNT(DISTINCT a.order_id) > 10  -- pair must appear in >10 orders
ORDER BY 3 DESC;


-- Q9 — Business impact of high-risk sellers
-- Risk seller = >X % of orders late. Compare their share of revenue vs late orders and 1–2 star reviews,
--   and estimate the net effect of restricting or removing them.
-- Reviews are collapsed to one row per order first (547 orders have several; a direct JOIN inflated revenue).
-- Bad review = late order rated 1–2 stars.

-- Q9.1 — Risk group vs others (threshold 20 %)
-- FINDING: 37 risk sellers make 1.7 % of revenue but 4.2 % of late orders and 4.8 % of bad reviews
--   (2.4–2.8x more harm than value).
WITH reviews_per_order AS (
    SELECT order_id, MIN(review_score) AS review_score
    FROM order_reviews
    GROUP BY 1
),
seller_stats AS (
    SELECT
        oi.seller_id AS seller,
        COUNT(DISTINCT oi.order_id) AS orders,
        SUM(oi.price)               AS revenue,
        COUNT(DISTINCT CASE WHEN o.order_delivered_customer_date::DATE > o.order_estimated_delivery_date::DATE
                            THEN oi.order_id END) AS late_orders,
        COUNT(DISTINCT CASE WHEN o.order_delivered_customer_date::DATE > o.order_estimated_delivery_date::DATE
                             AND r.review_score <= 2
                            THEN oi.order_id END) AS late_bad_reviews
    FROM order_items oi
    JOIN orders o                 ON oi.order_id = o.order_id
    LEFT JOIN reviews_per_order r ON oi.order_id = r.order_id
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
    GROUP BY 1
    HAVING COUNT(DISTINCT oi.order_id) > 10
),
groups AS (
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


-- Q9.2 — Net effect and sensitivity: remove risk sellers at 10 / 20 / 30 % thresholds
-- FINDING: 20 % is the most efficient: lose 1.7 % of revenue (~207k BRL), avoid 4.2 % of late orders,
--   ~800 BRL per avoided late order. 10 % would cost 17.5 % of revenue (1,043 BRL each); 30 % hits only 9 sellers.
-- RECOMMENDATION: Removal fixes only ~4 % of late orders. Use sanctions (warning, SLA, lower visibility) at 20 %.
--   The real gains are in carrier performance (Q2b: transport causes most of the delay) and
--   Northeast delivery estimates (Q6).
-- Assumption: risk sellers' revenue is fully lost (worst case). Lower revenue_lost_per_late_avoided = better.
WITH reviews_per_order AS (
    SELECT order_id, MIN(review_score) AS review_score
    FROM order_reviews
    GROUP BY 1
),
seller_stats AS (
    SELECT
        oi.seller_id AS seller,
        COUNT(DISTINCT oi.order_id) AS orders,
        SUM(oi.price)               AS revenue,
        COUNT(DISTINCT CASE WHEN o.order_delivered_customer_date::DATE > o.order_estimated_delivery_date::DATE
                            THEN oi.order_id END) AS late_orders,
        COUNT(DISTINCT CASE WHEN o.order_delivered_customer_date::DATE > o.order_estimated_delivery_date::DATE
                             AND r.review_score <= 2
                            THEN oi.order_id END) AS late_bad_reviews
    FROM order_items oi
    JOIN orders o                 ON oi.order_id = o.order_id
    LEFT JOIN reviews_per_order r ON oi.order_id = r.order_id
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
    GROUP BY 1
    HAVING COUNT(DISTINCT oi.order_id) > 10
),
thresholds AS (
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
