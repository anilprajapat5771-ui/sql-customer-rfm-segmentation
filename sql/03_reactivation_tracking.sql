-- =====================================================================
-- Reactivation tracking (MySQL 8+)
-- Question: of the customers who had gone quiet (no order for 90+ days)
-- when a win-back campaign started, how many came back within 60 days,
-- and how much revenue did they bring?
-- =====================================================================

WITH params AS (
    SELECT DATE('2026-03-01') AS campaign_start,
           60                 AS window_days,
           90                 AS inactive_days
),

-- Customers whose last order before the campaign was 90+ days earlier
inactive_at_start AS (
    SELECT
        o.customer_id,
        MAX(o.order_date)                               AS last_order_before,
        DATEDIFF(p.campaign_start, MAX(o.order_date))   AS days_inactive
    FROM orders o
    CROSS JOIN params p
    WHERE o.order_date < p.campaign_start
    GROUP BY o.customer_id, p.campaign_start, p.inactive_days
    HAVING DATEDIFF(p.campaign_start, MAX(o.order_date)) >= p.inactive_days
),

-- Orders those customers placed inside the campaign window
returned AS (
    SELECT
        i.customer_id,
        MIN(o.order_date)        AS first_return_date,
        COUNT(*)                 AS orders_in_window,
        SUM(o.bill_amount)       AS revenue_in_window
    FROM inactive_at_start i
    JOIN orders o  ON o.customer_id = i.customer_id
    CROSS JOIN params p
    WHERE o.order_date >= p.campaign_start
      AND DATEDIFF(o.order_date, p.campaign_start) < p.window_days
    GROUP BY i.customer_id
)

SELECT
    CASE
        WHEN i.days_inactive < 180 THEN '90-179 days'
        WHEN i.days_inactive < 365 THEN '180-364 days'
        ELSE '365+ days'
    END                                                   AS inactive_bucket,
    COUNT(*)                                              AS inactive_customers,
    COUNT(r.customer_id)                                  AS reactivated,
    ROUND(100.0 * COUNT(r.customer_id) / COUNT(*), 1)     AS reactivation_rate_pct,
    ROUND(COALESCE(SUM(r.revenue_in_window), 0), 0)       AS recovered_revenue
FROM inactive_at_start i
LEFT JOIN returned r ON r.customer_id = i.customer_id
GROUP BY 1
ORDER BY MIN(i.days_inactive);
