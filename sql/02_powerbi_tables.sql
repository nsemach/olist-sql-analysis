/* ============================================================
   Tables for the Power BI dashboard, exported to Parquet.
   Run from the repo root after 00_load_data.sql.
   Same rules as 01_analysis.sql: delivered orders with a delivery date,
   one review per order (lowest score), impossible lead times -> NULL.
   ============================================================ */

-- Fact table: one row per delivered order
COPY (
    WITH reviews_per_order AS (
        SELECT order_id, MIN(review_score) AS review_score
        FROM order_reviews
        GROUP BY 1
    ),
    revenue_per_order AS (
        SELECT order_id, SUM(price) AS revenue
        FROM order_items
        GROUP BY 1
    ),
    base AS (
        SELECT
            o.order_id,
            c.customer_unique_id,
            c.customer_state,
            o.order_purchase_timestamp::DATE      AS purchase_date,
            o.order_delivered_customer_date::DATE AS delivery_date,
            o.order_delivered_carrier_date::DATE  - o.order_purchase_timestamp::DATE      AS handling_days,
            o.order_delivered_customer_date::DATE - o.order_delivered_carrier_date::DATE  AS transport_days,
            o.order_delivered_customer_date::DATE - o.order_estimated_delivery_date::DATE AS days_late,
            r.review_score,
            v.revenue
        FROM orders o
        JOIN customers c                ON o.customer_id = c.customer_id
        LEFT JOIN reviews_per_order r   ON o.order_id = r.order_id
        LEFT JOIN revenue_per_order v   ON o.order_id = v.order_id
        WHERE o.order_status = 'delivered'
          AND o.order_delivered_customer_date IS NOT NULL
    )
    SELECT
        order_id,
        customer_unique_id,
        customer_state,
        CASE WHEN customer_state IN ('AC','AP','AM','PA','RO','RR','TO')                THEN 'North'
             WHEN customer_state IN ('AL','BA','CE','MA','PB','PE','PI','RN','SE')      THEN 'Northeast'
             WHEN customer_state IN ('DF','GO','MT','MS')                               THEN 'Center-West'
             WHEN customer_state IN ('ES','MG','RJ','SP')                               THEN 'Southeast'
             ELSE 'South'
        END AS region,
        purchase_date,
        delivery_date,
        -- 22 orders have impossible dates -> no lead time for them
        CASE WHEN handling_days >= 0 AND transport_days >= 0 THEN handling_days  END AS handling_days,
        CASE WHEN handling_days >= 0 AND transport_days >= 0 THEN transport_days END AS transport_days,
        days_late,
        -days_late                                       AS buffer_days,
        CASE WHEN days_late > 0 THEN 1 ELSE 0 END        AS is_late,
        CASE WHEN days_late > 0 THEN 'Late' ELSE 'On time' END AS delivery_status,
        CASE WHEN days_late > 0 THEN 2 ELSE 1 END        AS delivery_status_order,
        CASE WHEN days_late <= 0  THEN 'On time'
             WHEN days_late <= 5  THEN '1-5 days late'
             WHEN days_late <= 15 THEN '6-15 days late'
             ELSE '16+ days late'
        END AS delay_bucket,
        CASE WHEN days_late <= 0  THEN 1
             WHEN days_late <= 5  THEN 2
             WHEN days_late <= 15 THEN 3
             ELSE 4
        END AS delay_bucket_order,
        review_score,
        revenue
    FROM base
) TO 'powerbi/data/orders.parquet' (FORMAT PARQUET);


-- Daily rolling 30-day on-time rate with control limits (same logic as Q1 / Q5 / Q7)
COPY (
    WITH daily AS (
        SELECT
            o.order_delivered_customer_date::DATE AS delivery_date,
            SUM(CASE WHEN o.order_estimated_delivery_date::DATE - o.order_delivered_customer_date::DATE >= 0
                     THEN 1 ELSE 0 END) AS on_time_orders,
            COUNT(*) AS orders
        FROM orders o
        WHERE o.order_status = 'delivered'
          AND o.order_delivered_customer_date IS NOT NULL
        GROUP BY 1
    ),
    rolling AS (
        SELECT
            delivery_date,
            SUM(on_time_orders) OVER w30 * 1.0 / SUM(orders) OVER w30 AS rolling_on_time,
            SUM(orders) OVER w30 AS orders_last_30_days
        FROM daily
        WINDOW w30 AS (ORDER BY delivery_date RANGE BETWEEN INTERVAL 29 DAY PRECEDING AND CURRENT ROW)
    ),
    limits AS (
        SELECT
            *,
            AVG(rolling_on_time)    OVER () AS mean_on_time,
            STDDEV(rolling_on_time) OVER () AS stddev_on_time
        FROM rolling
        WHERE orders_last_30_days >= 100
    )
    SELECT
        delivery_date,
        rolling_on_time,
        orders_last_30_days,
        mean_on_time,
        mean_on_time - 2 * stddev_on_time AS lcl_2_sigma,
        mean_on_time - 3 * stddev_on_time AS lcl_3_sigma,
        CASE WHEN rolling_on_time < mean_on_time - 2 * stddev_on_time THEN 1 ELSE 0 END AS below_2_sigma
    FROM limits
    ORDER BY delivery_date
) TO 'powerbi/data/daily_on_time.parquet' (FORMAT PARQUET);
