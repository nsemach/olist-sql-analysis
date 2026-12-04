-- Load the Kaggle CSVs (in data/) into DuckDB. Run from the repo root.

CREATE OR REPLACE TABLE customers            AS SELECT * FROM read_csv_auto('data/olist_customers_dataset.csv');
CREATE OR REPLACE TABLE geolocation          AS SELECT * FROM read_csv_auto('data/olist_geolocation_dataset.csv');
CREATE OR REPLACE TABLE orders               AS SELECT * FROM read_csv_auto('data/olist_orders_dataset.csv');
CREATE OR REPLACE TABLE order_items          AS SELECT * FROM read_csv_auto('data/olist_order_items_dataset.csv');
CREATE OR REPLACE TABLE order_payments       AS SELECT * FROM read_csv_auto('data/olist_order_payments_dataset.csv');
CREATE OR REPLACE TABLE order_reviews        AS SELECT * FROM read_csv_auto('data/olist_order_reviews_dataset.csv');
CREATE OR REPLACE TABLE products             AS SELECT * FROM read_csv_auto('data/olist_products_dataset.csv');
CREATE OR REPLACE TABLE sellers              AS SELECT * FROM read_csv_auto('data/olist_sellers_dataset.csv');
CREATE OR REPLACE TABLE category_translation AS SELECT * FROM read_csv_auto('data/product_category_name_translation.csv');

-- Row counts
SELECT 'orders' AS table_name, COUNT(*) AS row_count FROM orders
UNION ALL SELECT 'order_items',          COUNT(*) FROM order_items
UNION ALL SELECT 'order_payments',       COUNT(*) FROM order_payments
UNION ALL SELECT 'order_reviews',        COUNT(*) FROM order_reviews
UNION ALL SELECT 'customers',            COUNT(*) FROM customers
UNION ALL SELECT 'sellers',              COUNT(*) FROM sellers
UNION ALL SELECT 'products',             COUNT(*) FROM products
UNION ALL SELECT 'geolocation',          COUNT(*) FROM geolocation
UNION ALL SELECT 'category_translation', COUNT(*) FROM category_translation;


-- Helper views used in 01_analysis.sql and 02_powerbi_tables.sql

-- One review per order (the lowest score if an order has several)
CREATE OR REPLACE VIEW reviews_per_order AS
SELECT order_id, MIN(review_score) AS review_score
FROM order_reviews
GROUP BY 1;

-- Daily on-time orders and the rolling 30-day on-time rate
-- RANGE = 30 calendar days. ROWS would cover more, because some days have no deliveries
CREATE OR REPLACE VIEW daily_on_time AS
WITH daily AS (
    SELECT
        o.order_delivered_customer_date::DATE AS delivery_date,
        SUM(CASE WHEN o.order_estimated_delivery_date::DATE - o.order_delivered_customer_date::DATE >= 0
                 THEN 1 ELSE 0 END) AS on_time_orders,
        COUNT(*) AS orders
    FROM orders o
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL  -- no delivery date -> leave out
    GROUP BY 1
)
SELECT
    delivery_date,
    on_time_orders,
    orders,
    SUM(on_time_orders) OVER w30 AS on_time_last_30_days,
    SUM(orders)         OVER w30 AS orders_last_30_days,
    100.0 * SUM(on_time_orders) OVER w30 / SUM(orders) OVER w30 AS on_time_pct
FROM daily
WINDOW w30 AS (ORDER BY delivery_date RANGE BETWEEN INTERVAL 29 DAY PRECEDING AND CURRENT ROW);

-- Seller Pareto by revenue: in_top_80 = seller is needed to reach 80 % of revenue
-- seller is the tie-breaker so the running total is stable
CREATE OR REPLACE VIEW seller_revenue_pareto AS
WITH revenue_per_seller AS (
    SELECT
        oi.seller_id AS seller,
        SUM(oi.price) AS revenue
    FROM order_items oi
    JOIN orders o ON oi.order_id = o.order_id
    WHERE o.order_status = 'delivered'  -- same scope as late orders
    GROUP BY 1
),
cumulative AS (
    SELECT
        seller,
        revenue,
        100.0 * SUM(revenue) OVER (ORDER BY revenue DESC, seller) / SUM(revenue) OVER () AS cumulative_pct
    FROM revenue_per_seller
)
SELECT
    seller,
    revenue,
    cumulative_pct,
    COALESCE(LAG(cumulative_pct) OVER (ORDER BY revenue DESC, seller) < 80, TRUE) AS in_top_80
FROM cumulative;

-- Seller Pareto by late orders (only sellers with at least one late order)
CREATE OR REPLACE VIEW seller_late_pareto AS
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
)
SELECT
    seller,
    late_orders,
    cumulative_pct,
    COALESCE(LAG(cumulative_pct) OVER (ORDER BY late_orders DESC, seller) < 80, TRUE) AS in_top_80
FROM cumulative;

-- Orders, revenue, late orders and late orders with a bad review (1-2 stars) per seller
-- only sellers with more than 10 delivered orders
CREATE OR REPLACE VIEW seller_stats AS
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
HAVING COUNT(DISTINCT oi.order_id) > 10;
