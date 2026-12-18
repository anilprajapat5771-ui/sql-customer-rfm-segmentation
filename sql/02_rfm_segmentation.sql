-- =====================================================================
-- RFM customer segmentation (MySQL 8+)
--   R = Recency   : days since the customer's last order
--   F = Frequency : number of orders
--   M = Monetary  : total spend
-- Each metric is scored 1-5 with NTILE, then customers are grouped into
-- business-friendly segments that marketing can act on.
-- =====================================================================

WITH params AS (
    SELECT DATE('2026-06-30') AS as_of          -- analysis date
),

customer_metrics AS (
    SELECT
        o.customer_id,
        DATEDIFF(p.as_of, MAX(o.order_date))  AS recency_days,
        COUNT(*)                              AS frequency,
        ROUND(SUM(o.bill_amount), 2)          AS monetary,
        ROUND(AVG(o.bill_amount), 2)          AS avg_bill
    FROM orders o
    CROSS JOIN params p
    WHERE o.order_date <= p.as_of
    GROUP BY o.customer_id, p.as_of
),

rfm_scores AS (
    SELECT
        cm.*,
        NTILE(5) OVER (ORDER BY recency_days DESC) AS r_score,  -- recent = 5
        NTILE(5) OVER (ORDER BY frequency ASC)     AS f_score,  -- frequent = 5
        NTILE(5) OVER (ORDER BY monetary ASC)      AS m_score   -- high spend = 5
    FROM customer_metrics cm
),

rfm_segments AS (
    SELECT
        s.*,
        ROUND((f_score + m_score) / 2.0, 1) AS fm_score,
        CASE
            WHEN r_score >= 4 AND (f_score + m_score) / 2.0 >= 4   THEN 'Champions'
            WHEN r_score >= 3 AND (f_score + m_score) / 2.0 >= 3   THEN 'Loyal Customers'
            WHEN r_score >= 4 AND (f_score + m_score) / 2.0 < 2    THEN 'New Customers'
            WHEN r_score >= 3                                       THEN 'Potential Loyalists'
            WHEN r_score <= 2 AND (f_score + m_score) / 2.0 >= 4   THEN 'Cannot Lose Them'
            WHEN r_score <= 2 AND (f_score + m_score) / 2.0 >= 2.5 THEN 'At Risk'
            WHEN r_score = 2                                        THEN 'Hibernating'
            ELSE 'Lost'
        END AS segment
    FROM rfm_scores s
)

-- 1) Segment summary: size, value and recommended action
SELECT
    segment,
    COUNT(*)                                        AS customers,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_customers,
    ROUND(SUM(monetary), 0)                         AS total_revenue,
    ROUND(100.0 * SUM(monetary) / SUM(SUM(monetary)) OVER (), 1) AS pct_revenue,
    ROUND(AVG(recency_days), 0)                     AS avg_recency_days,
    ROUND(AVG(frequency), 1)                        AS avg_orders,
    CASE segment
        WHEN 'Champions'           THEN 'Reward: early access, loyalty perks'
        WHEN 'Loyal Customers'     THEN 'Upsell combos and premium items'
        WHEN 'Potential Loyalists' THEN 'Membership / visit-based offers'
        WHEN 'New Customers'       THEN 'Welcome series, second-visit coupon'
        WHEN 'Cannot Lose Them'    THEN 'Personal call from outlet manager'
        WHEN 'At Risk'             THEN 'Win-back offer on WhatsApp'
        WHEN 'Hibernating'         THEN 'Low-cost reminder campaign'
        ELSE                            'Exclude from paid campaigns'
    END                                             AS recommended_action
FROM rfm_segments
GROUP BY segment
ORDER BY total_revenue DESC;

-- 2) Customer-level list for the CRM / campaign team
--    (uncomment to export)
-- SELECT c.customer_id, c.customer_name, c.home_outlet,
--        r.recency_days, r.frequency, r.monetary,
--        r.r_score, r.f_score, r.m_score, r.segment
-- FROM rfm_segments r
-- JOIN customers c ON c.customer_id = r.customer_id
-- ORDER BY r.segment, r.monetary DESC;
