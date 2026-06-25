-- =============================================================================
-- Financial Intelligence Platform
-- Mutual Fund Analytics & Performance Evaluation System
-- =============================================================================
-- File        : sql/queries.sql
-- Description : Analytical SQL queries for reporting, dashboards, and data QA
-- Author      : Kaushik Jadhav — Data Analyst Intern
-- Version     : 2.0.0
-- Pre-req     : schema.sql must be applied first
-- =============================================================================

-- =============================================================================
-- SECTION 1 — UNIVERSE OVERVIEW
-- =============================================================================

-- Q1: Total schemes by fund type and plan
-- Gives a breakdown of how many schemes exist per category and plan type.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fund_type,
    plan_type,
    COUNT(*)                                        AS scheme_count,
    COUNT(*) FILTER (WHERE option_type = 'Growth')  AS growth_schemes,
    COUNT(*) FILTER (WHERE option_type = 'IDCW')    AS idcw_schemes
FROM fund_schemes
WHERE is_active = TRUE
GROUP BY fund_type, plan_type
ORDER BY fund_type, plan_type;


-- Q2: Top 10 AMCs by total AUM
-- Which Asset Management Companies manage the most money?
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    a.amc_name,
    ROUND(SUM(au.aum_crores), 0)           AS total_aum_crores,
    ROUND(SUM(au.aum_crores) / SUM(SUM(au.aum_crores)) OVER () * 100, 2) AS market_share_pct,
    COUNT(DISTINCT fs.scheme_code)         AS scheme_count
FROM amcs a
JOIN fund_schemes fs ON fs.amc_id = a.amc_id
JOIN LATERAL (
    SELECT aum_crores FROM aum_daily WHERE scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
) au ON TRUE
WHERE fs.is_active = TRUE
  AND fs.plan_type = 'Direct'
  AND fs.option_type = 'Growth'
GROUP BY a.amc_name
ORDER BY total_aum_crores DESC
LIMIT 10;


-- Q3: AUM distribution by fund type
-- How is total industry AUM split between Equity, Debt, Hybrid, etc.?
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.fund_type,
    ROUND(SUM(au.aum_crores), 0)           AS total_aum_crores,
    ROUND(SUM(au.aum_crores) / SUM(SUM(au.aum_crores)) OVER () * 100, 2) AS aum_share_pct
FROM fund_schemes fs
JOIN LATERAL (
    SELECT aum_crores FROM aum_daily WHERE scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
) au ON TRUE
WHERE fs.is_active = TRUE
  AND fs.plan_type = 'Direct'
  AND fs.option_type = 'Growth'
GROUP BY fs.fund_type
ORDER BY total_aum_crores DESC;


-- =============================================================================
-- SECTION 2 — PERFORMANCE ANALYTICS
-- =============================================================================

-- Q4: Top 20 Equity funds by 5-year CAGR (Direct Growth, minimum AUM 500 Cr)
-- Identifies the strongest long-term performers in the equity universe.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.scheme_code,
    fs.scheme_name,
    a.amc_name,
    fs.sub_category,
    m.cagr_1y,
    m.cagr_3y,
    m.cagr_5y,
    m.sharpe_ratio,
    m.standard_deviation,
    m.consistency_score,
    au.aum_crores,
    t.ter_percent
FROM v_fund_latest_metrics v
JOIN fund_schemes fs ON fs.scheme_code = v.scheme_code
JOIN amcs a          ON a.amc_id = fs.amc_id
LEFT JOIN LATERAL (SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1) m  ON TRUE
LEFT JOIN LATERAL (SELECT * FROM aum_daily   ad WHERE ad.scheme_code = fs.scheme_code ORDER BY aum_date     DESC LIMIT 1) au ON TRUE
LEFT JOIN LATERAL (SELECT * FROM ter_history th WHERE th.scheme_code = fs.scheme_code ORDER BY ter_date     DESC LIMIT 1) t  ON TRUE
WHERE fs.fund_type    = 'Equity'
  AND fs.plan_type    = 'Direct'
  AND fs.option_type  = 'Growth'
  AND m.cagr_5y       IS NOT NULL
  AND au.aum_crores   >= 500
ORDER BY m.cagr_5y DESC
LIMIT 20;


-- Q5: Within-category performance ranking (Sharpe Ratio percentile)
-- Rank every equity fund within its sub-category by Sharpe Ratio.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.scheme_code,
    fs.scheme_name,
    a.amc_name,
    fs.sub_category,
    m.sharpe_ratio,
    m.cagr_3y,
    m.standard_deviation,
    ROUND(PERCENT_RANK() OVER (
        PARTITION BY fs.sub_category
        ORDER BY m.sharpe_ratio NULLS LAST
    ) * 100, 1)                                    AS sharpe_percentile_in_category,
    ROUND(PERCENT_RANK() OVER (
        PARTITION BY fs.sub_category
        ORDER BY m.cagr_3y NULLS LAST
    ) * 100, 1)                                    AS cagr3y_percentile_in_category
FROM fund_schemes fs
JOIN amcs a ON a.amc_id = fs.amc_id
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
WHERE fs.fund_type   = 'Equity'
  AND fs.plan_type   = 'Direct'
  AND fs.option_type = 'Growth'
  AND m.sharpe_ratio IS NOT NULL
ORDER BY fs.sub_category, sharpe_percentile_in_category DESC;


-- Q6: Beat-benchmark analysis by sub-category
-- What percentage of funds beat their benchmark on 3Y CAGR?
-- Uses Jensen's Alpha > 0 as the beat-benchmark indicator.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.sub_category,
    COUNT(*)                                                    AS total_funds,
    COUNT(*) FILTER (WHERE m.jensens_alpha > 0)                AS funds_beating_benchmark,
    ROUND(
        COUNT(*) FILTER (WHERE m.jensens_alpha > 0)::NUMERIC
        / NULLIF(COUNT(*), 0) * 100, 1
    )                                                           AS beat_benchmark_pct,
    ROUND(AVG(m.jensens_alpha), 4)                             AS avg_alpha,
    ROUND(AVG(m.information_ratio), 4)                         AS avg_information_ratio
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
WHERE fs.fund_type   = 'Equity'
  AND fs.plan_type   = 'Direct'
  AND fs.option_type = 'Growth'
  AND m.jensens_alpha IS NOT NULL
GROUP BY fs.sub_category
ORDER BY beat_benchmark_pct DESC;


-- Q7: Rolling return quality analysis
-- Funds with the best rolling 3Y return characteristics (high median, low tail risk).
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.scheme_code,
    fs.scheme_name,
    fs.sub_category,
    m.rolling_3y_p10          AS worst_10pct_3y_return,
    m.rolling_3y_p25          AS p25_3y_return,
    m.rolling_3y_median       AS median_3y_return,
    m.rolling_3y_p75          AS p75_3y_return,
    m.rolling_3y_p90          AS best_10pct_3y_return,
    m.rolling_1y_positive_pct AS pct_positive_1y_windows,
    m.cagr_3y                 AS point_cagr_3y,
    m.consistency_score
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
WHERE fs.fund_type    = 'Equity'
  AND fs.plan_type    = 'Direct'
  AND fs.option_type  = 'Growth'
  AND m.rolling_3y_p10 IS NOT NULL
  AND m.rolling_1y_positive_pct >= 80  -- At least 80% of 1Y windows positive
ORDER BY m.rolling_3y_median DESC NULLS LAST
LIMIT 20;


-- =============================================================================
-- SECTION 3 — RISK ANALYTICS
-- =============================================================================

-- Q8: Risk distribution — SEBI Riskometer summary by category
-- How is the risk spread across the fund universe?
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.fund_type,
    r.risk_level,
    COUNT(*)                                                AS fund_count,
    ROUND(SUM(au.aum_crores), 0)                           AS total_aum_crores,
    ROUND(AVG(m.standard_deviation), 2)                    AS avg_std_dev,
    ROUND(AVG(m.sharpe_ratio), 4)                          AS avg_sharpe
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT risk_level FROM riskometer_history rh WHERE rh.scheme_code = fs.scheme_code ORDER BY riskometer_date DESC LIMIT 1
) r ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
LEFT JOIN LATERAL (
    SELECT aum_crores FROM aum_daily ad WHERE ad.scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
) au ON TRUE
WHERE fs.is_active   = TRUE
  AND fs.plan_type   = 'Direct'
  AND fs.option_type = 'Growth'
  AND r.risk_level   IS NOT NULL
GROUP BY fs.fund_type, r.risk_level
ORDER BY fs.fund_type,
    CASE r.risk_level
        WHEN 'Low'              THEN 1
        WHEN 'Low to Moderate'  THEN 2
        WHEN 'Moderate'         THEN 3
        WHEN 'Moderately High'  THEN 4
        WHEN 'High'             THEN 5
        WHEN 'Very High'        THEN 6
    END;


-- Q9: Drawdown analysis — worst drawdown funds and recovery speed
-- Identify funds with the deepest drawdowns and slowest recovery.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.scheme_code,
    fs.scheme_name,
    fs.sub_category,
    m.max_drawdown,
    m.max_drawdown_peak_date,
    m.max_drawdown_trough_date,
    m.max_drawdown_recovery_date,
    CASE
        WHEN m.max_drawdown_recovery_date IS NOT NULL
        THEN (m.max_drawdown_recovery_date - m.max_drawdown_trough_date)
        ELSE NULL
    END                                                     AS recovery_days,
    CASE
        WHEN m.max_drawdown_recovery_date IS NULL THEN 'Not Recovered'
        WHEN (m.max_drawdown_recovery_date - m.max_drawdown_trough_date) <= 180 THEN 'Fast (<6M)'
        WHEN (m.max_drawdown_recovery_date - m.max_drawdown_trough_date) <= 365 THEN 'Medium (6-12M)'
        ELSE 'Slow (>12M)'
    END                                                     AS recovery_speed,
    m.calmar_ratio
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
WHERE fs.fund_type   = 'Equity'
  AND fs.plan_type   = 'Direct'
  AND fs.option_type = 'Growth'
  AND m.max_drawdown IS NOT NULL
ORDER BY m.max_drawdown ASC  -- Most negative first
LIMIT 30;


-- Q10: Risk efficiency frontier — Sharpe vs Standard Deviation scatter data
-- Data for plotting the risk-adjusted efficiency frontier.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.scheme_code,
    fs.scheme_name,
    fs.sub_category,
    m.standard_deviation    AS x_std_dev,
    m.sharpe_ratio          AS y_sharpe,
    m.cagr_3y               AS z_cagr_3y,
    au.aum_crores           AS bubble_size_aum,
    m.risk_level
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
LEFT JOIN LATERAL (
    SELECT aum_crores FROM aum_daily ad WHERE ad.scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
) au ON TRUE
WHERE fs.fund_type    = 'Equity'
  AND fs.plan_type    = 'Direct'
  AND fs.option_type  = 'Growth'
  AND m.standard_deviation IS NOT NULL
  AND m.sharpe_ratio  IS NOT NULL
ORDER BY m.sharpe_ratio DESC NULLS LAST;


-- =============================================================================
-- SECTION 4 — EXPENSE RATIO (TER) ANALYSIS
-- =============================================================================

-- Q11: Direct vs Regular TER comparison by sub-category
-- Quantifies the cost advantage of Direct plans over Regular plans.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    d.sub_category,
    ROUND(AVG(d.ter_percent), 4)            AS avg_ter_direct,
    ROUND(AVG(r.ter_percent), 4)            AS avg_ter_regular,
    ROUND(AVG(r.ter_percent) - AVG(d.ter_percent), 4) AS ter_gap_pct,
    COUNT(DISTINCT d.scheme_code)           AS direct_fund_count
FROM (
    SELECT fs.scheme_code, fs.sub_category, t.ter_percent
    FROM fund_schemes fs
    JOIN LATERAL (
        SELECT ter_percent FROM ter_history WHERE scheme_code = fs.scheme_code ORDER BY ter_date DESC LIMIT 1
    ) t ON TRUE
    WHERE fs.fund_type = 'Equity' AND fs.plan_type = 'Direct' AND fs.option_type = 'Growth'
) d
JOIN (
    SELECT fs.scheme_code, fs.sub_category, t.ter_percent,
           REGEXP_REPLACE(fs.scheme_name, ' - Direct Plan', '') AS base_name
    FROM fund_schemes fs
    JOIN LATERAL (
        SELECT ter_percent FROM ter_history WHERE scheme_code = fs.scheme_code ORDER BY ter_date DESC LIMIT 1
    ) t ON TRUE
    WHERE fs.fund_type = 'Equity' AND fs.plan_type = 'Regular' AND fs.option_type = 'Growth'
) r ON r.sub_category = d.sub_category
GROUP BY d.sub_category
ORDER BY ter_gap_pct DESC;


-- Q12: Cost-adjusted return analysis (returns net of TER)
-- How much of a fund's gross CAGR is lost to expense ratio?
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.scheme_code,
    fs.scheme_name,
    fs.sub_category,
    m.cagr_3y                                           AS gross_cagr_3y,
    t.ter_percent,
    ROUND((m.cagr_3y - t.ter_percent)::NUMERIC, 4)    AS approx_net_cagr_3y,
    ROUND(t.ter_percent / NULLIF(m.cagr_3y, 0) * 100, 2) AS ter_as_pct_of_return
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM ter_history th WHERE th.scheme_code = fs.scheme_code ORDER BY ter_date DESC LIMIT 1
) t ON TRUE
WHERE fs.fund_type   = 'Equity'
  AND fs.plan_type   = 'Direct'
  AND fs.option_type = 'Growth'
  AND m.cagr_3y      IS NOT NULL
  AND t.ter_percent  IS NOT NULL
  AND m.cagr_3y      > 0
ORDER BY ter_as_pct_of_return ASC
LIMIT 30;


-- =============================================================================
-- SECTION 5 — BENCHMARK ANALYSIS
-- =============================================================================

-- Q13: Alpha generation summary by benchmark
-- Which benchmarks have the most funds generating positive Alpha?
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    bm.declared_benchmark_name,
    COUNT(*)                                                        AS fund_count,
    ROUND(AVG(m.jensens_alpha), 4)                                 AS avg_alpha,
    ROUND(AVG(m.information_ratio), 4)                             AS avg_ir,
    COUNT(*) FILTER (WHERE m.jensens_alpha > 0)                    AS alpha_positive_count,
    ROUND(COUNT(*) FILTER (WHERE m.jensens_alpha > 0)::NUMERIC
          / NULLIF(COUNT(*), 0) * 100, 1)                          AS pct_alpha_positive,
    ROUND(AVG(m.beta), 4)                                          AS avg_beta,
    ROUND(AVG(m.r_squared), 2)                                     AS avg_r_squared
FROM fund_schemes fs
JOIN fund_benchmark_mapping bm ON bm.scheme_code = fs.scheme_code
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
WHERE fs.fund_type   = 'Equity'
  AND fs.plan_type   = 'Direct'
  AND fs.option_type = 'Growth'
  AND m.jensens_alpha IS NOT NULL
GROUP BY bm.declared_benchmark_name
HAVING COUNT(*) >= 5
ORDER BY avg_alpha DESC;


-- Q14: Low-beta, high-Sharpe funds (Capital Preservation candidates)
-- Finds funds with below-market beta but above-average risk-adjusted returns.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.scheme_code,
    fs.scheme_name,
    fs.sub_category,
    m.beta,
    m.downside_capture,
    m.sharpe_ratio,
    m.sortino_ratio,
    m.cagr_3y,
    m.max_drawdown,
    au.aum_crores
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
LEFT JOIN LATERAL (
    SELECT aum_crores FROM aum_daily ad WHERE ad.scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
) au ON TRUE
WHERE fs.fund_type     = 'Equity'
  AND fs.plan_type     = 'Direct'
  AND fs.option_type   = 'Growth'
  AND m.beta           IS NOT NULL
  AND m.beta           < 0.90          -- Lower market sensitivity
  AND m.downside_capture IS NOT NULL
  AND m.downside_capture < 90          -- Participates less in down moves
  AND m.sharpe_ratio   IS NOT NULL
  AND m.sharpe_ratio   > 0.5           -- Decent risk-adjusted return
ORDER BY m.sortino_ratio DESC NULLS LAST
LIMIT 20;


-- =============================================================================
-- SECTION 6 — DATA QUALITY & RECONCILIATION
-- =============================================================================

-- Q15: Data coverage audit — metrics completeness per category
-- Measures what % of funds have each metric computed.
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.fund_type,
    COUNT(*)                                                                AS total_schemes,
    COUNT(*) FILTER (WHERE m.cagr_1y IS NOT NULL)                          AS with_cagr_1y,
    ROUND(COUNT(*) FILTER (WHERE m.cagr_1y IS NOT NULL)::NUMERIC / COUNT(*) * 100, 1) AS pct_cagr_1y,
    COUNT(*) FILTER (WHERE m.cagr_3y IS NOT NULL)                          AS with_cagr_3y,
    ROUND(COUNT(*) FILTER (WHERE m.cagr_3y IS NOT NULL)::NUMERIC / COUNT(*) * 100, 1) AS pct_cagr_3y,
    COUNT(*) FILTER (WHERE m.sharpe_ratio IS NOT NULL)                     AS with_sharpe,
    ROUND(COUNT(*) FILTER (WHERE m.sharpe_ratio IS NOT NULL)::NUMERIC / COUNT(*) * 100, 1) AS pct_sharpe,
    COUNT(*) FILTER (WHERE m.beta IS NOT NULL)                             AS with_beta,
    ROUND(COUNT(*) FILTER (WHERE m.beta IS NOT NULL)::NUMERIC / COUNT(*) * 100, 1) AS pct_beta,
    COUNT(*) FILTER (WHERE m.consistency_score IS NOT NULL)                AS with_consistency,
    COUNT(*) FILTER (WHERE au.aum_crores IS NOT NULL)                      AS with_aum,
    COUNT(*) FILTER (WHERE t.ter_percent IS NOT NULL)                      AS with_ter
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
LEFT JOIN LATERAL (
    SELECT aum_crores FROM aum_daily ad WHERE ad.scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
) au ON TRUE
LEFT JOIN LATERAL (
    SELECT ter_percent FROM ter_history th WHERE th.scheme_code = fs.scheme_code ORDER BY ter_date DESC LIMIT 1
) t ON TRUE
WHERE fs.is_active   = TRUE
  AND fs.plan_type   = 'Direct'
  AND fs.option_type = 'Growth'
GROUP BY fs.fund_type
ORDER BY total_schemes DESC;


-- Q16: NAV data freshness check
-- Are any schemes missing recent NAV updates?
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    fs.scheme_code,
    fs.scheme_name,
    fs.fund_type,
    MAX(nd.nav_date)                AS latest_nav_date,
    CURRENT_DATE - MAX(nd.nav_date) AS days_stale,
    MAX(nd.nav)                     AS latest_nav
FROM fund_schemes fs
LEFT JOIN nav_daily nd ON nd.scheme_code = fs.scheme_code
WHERE fs.is_active = TRUE
GROUP BY fs.scheme_code, fs.scheme_name, fs.fund_type
HAVING MAX(nd.nav_date) < CURRENT_DATE - INTERVAL '5 days'   -- More than 5 days old
   OR MAX(nd.nav_date) IS NULL
ORDER BY days_stale DESC NULLS FIRST
LIMIT 50;


-- Q17: Sync log summary — recent data refresh history
-- When was each data source last refreshed successfully?
-- ─────────────────────────────────────────────────────────────────────────────
SELECT
    sync_type,
    triggered_by,
    MAX(started_at)             AS last_sync_start,
    MAX(completed_at)           AS last_sync_complete,
    MAX(records_processed)      AS last_records_processed,
    COUNT(*) FILTER (WHERE status = 'success')  AS success_count,
    COUNT(*) FILTER (WHERE status = 'failed')   AS failure_count
FROM sync_log
WHERE started_at >= NOW() - INTERVAL '7 days'
GROUP BY sync_type, triggered_by
ORDER BY sync_type, last_sync_start DESC;


-- =============================================================================
-- SECTION 7 — PORTFOLIO ANALYTICS
-- =============================================================================

-- Q18: Correlation analysis between two funds (by scheme_code)
-- Computes Pearson correlation of monthly returns between any two funds.
-- Replace 120503 and 119551 with target scheme codes.
-- ─────────────────────────────────────────────────────────────────────────────
WITH monthly_fund_a AS (
    SELECT
        DATE_TRUNC('month', nav_date) AS month,
        LAST_VALUE(nav) OVER (
            PARTITION BY DATE_TRUNC('month', nav_date)
            ORDER BY nav_date
            ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
        )                              AS eom_nav
    FROM nav_daily
    WHERE scheme_code = 120503        -- Replace with Fund A scheme code
),
monthly_fund_b AS (
    SELECT
        DATE_TRUNC('month', nav_date) AS month,
        LAST_VALUE(nav) OVER (
            PARTITION BY DATE_TRUNC('month', nav_date)
            ORDER BY nav_date
            ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
        )                              AS eom_nav
    FROM nav_daily
    WHERE scheme_code = 119551        -- Replace with Fund B scheme code
),
returns AS (
    SELECT
        a.month,
        (a.eom_nav - LAG(a.eom_nav) OVER (ORDER BY a.month)) / LAG(a.eom_nav) OVER (ORDER BY a.month) AS ret_a,
        (b.eom_nav - LAG(b.eom_nav) OVER (ORDER BY b.month)) / LAG(b.eom_nav) OVER (ORDER BY b.month) AS ret_b
    FROM monthly_fund_a a
    JOIN monthly_fund_b b USING (month)
)
SELECT
    ROUND(CORR(ret_a, ret_b)::NUMERIC, 4)              AS pearson_correlation,
    COUNT(*)                                            AS months_of_data,
    ROUND(AVG(ret_a) * 12 * 100, 2)                   AS fund_a_annualised_return_pct,
    ROUND(AVG(ret_b) * 12 * 100, 2)                   AS fund_b_annualised_return_pct,
    ROUND(STDDEV(ret_a) * SQRT(12) * 100, 2)          AS fund_a_annual_std_dev_pct,
    ROUND(STDDEV(ret_b) * SQRT(12) * 100, 2)          AS fund_b_annual_std_dev_pct
FROM returns
WHERE ret_a IS NOT NULL AND ret_b IS NOT NULL;


-- Q19: SIP return simulation
-- Simulates a fixed monthly SIP into a fund over a given period.
-- Replace 120503 with the target scheme code; adjust sip_amount as needed.
-- ─────────────────────────────────────────────────────────────────────────────
WITH sip_params AS (
    SELECT
        120503          AS scheme_code,     -- Target scheme code
        10000           AS sip_amount,      -- Monthly SIP amount (INR)
        '2019-01-01'::DATE AS sip_start,
        '2024-01-01'::DATE AS sip_end
),
monthly_navs AS (
    SELECT DISTINCT ON (DATE_TRUNC('month', nav_date))
        DATE_TRUNC('month', nav_date)   AS sip_month,
        nav
    FROM nav_daily nd
    JOIN sip_params sp ON nd.scheme_code = sp.scheme_code
    WHERE nav_date BETWEEN (SELECT sip_start FROM sip_params)
                       AND (SELECT sip_end   FROM sip_params)
    ORDER BY DATE_TRUNC('month', nav_date), nav_date ASC
),
sip_units AS (
    SELECT
        sip_month,
        nav,
        (SELECT sip_amount FROM sip_params) AS invested,
        (SELECT sip_amount FROM sip_params) / nav AS units_bought,
        SUM((SELECT sip_amount FROM sip_params) / nav) OVER (ORDER BY sip_month) AS cumulative_units,
        SUM((SELECT sip_amount FROM sip_params)) OVER (ORDER BY sip_month)       AS cumulative_invested
    FROM monthly_navs
),
final_nav AS (
    SELECT nav FROM nav_daily
    WHERE scheme_code = (SELECT scheme_code FROM sip_params)
    ORDER BY nav_date DESC LIMIT 1
)
SELECT
    COUNT(*)                                                    AS sip_installments,
    MAX(s.cumulative_invested)                                  AS total_invested_inr,
    ROUND(MAX(s.cumulative_units) * fn.nav, 0)                AS current_value_inr,
    ROUND((MAX(s.cumulative_units) * fn.nav - MAX(s.cumulative_invested)) / MAX(s.cumulative_invested) * 100, 2) AS total_return_pct,
    fn.nav                                                      AS current_nav
FROM sip_units s, final_nav fn
GROUP BY fn.nav;


-- =============================================================================
-- SECTION 8 — TOP FUNDS DASHBOARD QUERIES
-- =============================================================================

-- Q20: Top 5 funds per sub-category by Consistency Score
-- Used for the Top Funds Dashboard view.
-- ─────────────────────────────────────────────────────────────────────────────
WITH ranked AS (
    SELECT
        fs.scheme_code,
        fs.scheme_name,
        a.amc_name,
        fs.sub_category,
        m.consistency_score,
        m.cagr_3y,
        m.sharpe_ratio,
        m.max_drawdown,
        au.aum_crores,
        t.ter_percent,
        ROW_NUMBER() OVER (
            PARTITION BY fs.sub_category
            ORDER BY m.consistency_score DESC NULLS LAST
        ) AS rank_in_category
    FROM fund_schemes fs
    JOIN amcs a ON a.amc_id = fs.amc_id
    LEFT JOIN LATERAL (
        SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
    ) m ON TRUE
    LEFT JOIN LATERAL (
        SELECT aum_crores FROM aum_daily ad WHERE ad.scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
    ) au ON TRUE
    LEFT JOIN LATERAL (
        SELECT ter_percent FROM ter_history th WHERE th.scheme_code = fs.scheme_code ORDER BY ter_date DESC LIMIT 1
    ) t ON TRUE
    WHERE fs.fund_type   = 'Equity'
      AND fs.plan_type   = 'Direct'
      AND fs.option_type = 'Growth'
      AND m.consistency_score IS NOT NULL
      AND au.aum_crores  >= 100   -- Minimum 100 Cr AUM filter
)
SELECT *
FROM ranked
WHERE rank_in_category <= 5
ORDER BY sub_category, rank_in_category;

-- =============================================================================
-- END OF QUERIES
-- =============================================================================
