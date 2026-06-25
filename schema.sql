-- =============================================================================
-- Financial Intelligence Platform
-- Mutual Fund Analytics & Performance Evaluation System
-- =============================================================================
-- File        : sql/schema.sql
-- Description : Full DDL — all CREATE TABLE statements
--               This schema is the PostgreSQL migration target for the current
--               JSON flat-file storage. The application currently runs on
--               in-memory + JSON persistence; use this schema when migrating
--               to a relational database backend.
-- Author      : Kaushik Jadhav — Data Analyst Intern
-- Version     : 2.0.0
-- =============================================================================

-- Enable UUID extension for primary keys
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- =============================================================================
-- SECTION 1 — FUND MASTER DATA
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: amcs
-- Asset Management Companies registered with SEBI/AMFI
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS amcs (
    amc_id          SERIAL PRIMARY KEY,
    amc_name        VARCHAR(255)    NOT NULL UNIQUE,
    amc_code        VARCHAR(20),                        -- AMFI internal AMC code (if available)
    sebi_reg_no     VARCHAR(50),                        -- SEBI registration number
    website         VARCHAR(255),
    created_at      TIMESTAMPTZ     DEFAULT NOW(),
    updated_at      TIMESTAMPTZ     DEFAULT NOW()
);

COMMENT ON TABLE amcs IS 'Asset Management Companies registered with SEBI. Parent entity for all mutual fund schemes.';

-- -----------------------------------------------------------------------------
-- TABLE: fund_schemes
-- Core fund metadata — one row per AMFI scheme code
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS fund_schemes (
    scheme_code     INTEGER         PRIMARY KEY,         -- AMFI scheme code (5–6 digits)
    isin_growth     VARCHAR(20),                         -- ISIN for Growth option
    isin_idcw       VARCHAR(20),                         -- ISIN for IDCW (Dividend) option
    scheme_name     VARCHAR(500)    NOT NULL,
    amc_id          INTEGER         NOT NULL REFERENCES amcs(amc_id),
    fund_type       VARCHAR(50)     NOT NULL,            -- Equity | Debt | Hybrid | Solution Oriented | Other
    sub_category    VARCHAR(100),                        -- Large Cap | Mid Cap | Small Cap | Flexi Cap | ELSS | etc.
    scheme_category VARCHAR(200),                        -- AMFI detailed category label
    plan_type       VARCHAR(20)     NOT NULL,            -- Direct | Regular
    option_type     VARCHAR(20)     NOT NULL,            -- Growth | IDCW
    is_active       BOOLEAN         DEFAULT TRUE,
    launch_date     DATE,
    created_at      TIMESTAMPTZ     DEFAULT NOW(),
    updated_at      TIMESTAMPTZ     DEFAULT NOW(),

    CONSTRAINT chk_fund_type     CHECK (fund_type IN ('Equity','Debt','Hybrid','Solution Oriented','Other')),
    CONSTRAINT chk_plan_type     CHECK (plan_type IN ('Direct','Regular')),
    CONSTRAINT chk_option_type   CHECK (option_type IN ('Growth','IDCW'))
);

COMMENT ON TABLE fund_schemes IS 'Master table for all mutual fund schemes as listed in the AMFI NAV feed.';
COMMENT ON COLUMN fund_schemes.scheme_code IS 'AMFI scheme code — unique identifier used throughout the platform.';
COMMENT ON COLUMN fund_schemes.fund_type IS 'Top-level AMFI/SEBI category: Equity, Debt, Hybrid, Solution Oriented, Other.';

CREATE INDEX idx_fund_schemes_fund_type    ON fund_schemes(fund_type);
CREATE INDEX idx_fund_schemes_sub_category ON fund_schemes(sub_category);
CREATE INDEX idx_fund_schemes_amc_id       ON fund_schemes(amc_id);
CREATE INDEX idx_fund_schemes_plan_type    ON fund_schemes(plan_type);
CREATE INDEX idx_fund_schemes_is_active    ON fund_schemes(is_active);

-- =============================================================================
-- SECTION 2 — NAV DATA
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: nav_daily
-- Daily NAV history for each scheme — sourced from mfapi.in
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS nav_daily (
    id              BIGSERIAL       PRIMARY KEY,
    scheme_code     INTEGER         NOT NULL REFERENCES fund_schemes(scheme_code),
    nav_date        DATE            NOT NULL,
    nav             NUMERIC(18,4)   NOT NULL CHECK (nav > 0),
    repurchase_price NUMERIC(18,4),
    sale_price      NUMERIC(18,4),
    source          VARCHAR(50)     DEFAULT 'mfapi.in',
    created_at      TIMESTAMPTZ     DEFAULT NOW(),

    CONSTRAINT uq_nav_daily_scheme_date UNIQUE (scheme_code, nav_date)
);

COMMENT ON TABLE nav_daily IS 'Daily NAV history per scheme. Primary source: mfapi.in with 24h cache TTL.';
COMMENT ON COLUMN nav_daily.nav IS 'Net Asset Value in Indian Rupees (INR). Must be positive.';

CREATE INDEX idx_nav_daily_scheme_date  ON nav_daily(scheme_code, nav_date DESC);
CREATE INDEX idx_nav_daily_nav_date     ON nav_daily(nav_date);

-- =============================================================================
-- SECTION 3 — PERFORMANCE METRICS
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: fund_metrics
-- Computed quantitative metrics per scheme — refreshed daily at boot
-- All ratio fields: NULL = insufficient data; exact 'N.A.' displayed to user
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS fund_metrics (
    id                      BIGSERIAL       PRIMARY KEY,
    scheme_code             INTEGER         NOT NULL REFERENCES fund_schemes(scheme_code),
    computed_at             TIMESTAMPTZ     NOT NULL DEFAULT NOW(),

    -- ── Returns ──────────────────────────────────────────────────────────────
    cagr_1y                 NUMERIC(10,4),              -- 1-year CAGR (%)
    cagr_3y                 NUMERIC(10,4),              -- 3-year CAGR (%)
    cagr_5y                 NUMERIC(10,4),              -- 5-year CAGR (%)
    cagr_since_inception    NUMERIC(10,4),              -- CAGR since scheme launch (%)
    data_quality_flag       JSONB,                      -- {cagr1y: gapDays, ...} — gap used in lookback

    -- ── Rolling Returns ───────────────────────────────────────────────────────
    rolling_1y_min          NUMERIC(10,4),              -- Min 1Y rolling return (%)
    rolling_1y_max          NUMERIC(10,4),              -- Max 1Y rolling return (%)
    rolling_1y_positive_pct NUMERIC(6,2),               -- % of windows with positive return
    rolling_3y_p10          NUMERIC(10,4),              -- 10th percentile 3Y rolling return (%)
    rolling_3y_p25          NUMERIC(10,4),              -- 25th percentile
    rolling_3y_p75          NUMERIC(10,4),              -- 75th percentile
    rolling_3y_p90          NUMERIC(10,4),              -- 90th percentile
    rolling_3y_median       NUMERIC(10,4),              -- Median 3Y rolling return (%)

    -- ── Risk ─────────────────────────────────────────────────────────────────
    standard_deviation      NUMERIC(10,4),              -- Annualised StdDev of monthly returns (%)
    max_drawdown            NUMERIC(10,4),              -- Maximum drawdown (%, negative value)
    max_drawdown_peak_date  DATE,                       -- Date of NAV peak before drawdown
    max_drawdown_trough_date DATE,                      -- Date of NAV trough
    max_drawdown_recovery_date DATE,                    -- Date NAV recovered to pre-drawdown peak
    risk_level              VARCHAR(50),                -- SEBI Riskometer label (or percentile-derived)
    risk_level_source       VARCHAR(20) DEFAULT 'computed', -- 'amfi' | 'computed'

    -- ── Risk-Adjusted Returns ─────────────────────────────────────────────────
    sharpe_ratio            NUMERIC(10,4),              -- (R_fund - R_f) / σ_fund; 36M lookback
    sortino_ratio           NUMERIC(10,4),              -- (R_fund - R_f) / σ_downside
    calmar_ratio            NUMERIC(10,4),              -- 3Y CAGR / |Max Drawdown|

    -- ── Benchmark-Relative ───────────────────────────────────────────────────
    beta                    NUMERIC(10,4),              -- Cov(fund,TRI) / Var(TRI); 36M lookback
    jensens_alpha           NUMERIC(10,4),              -- Excess return above CAPM prediction (%)
    information_ratio       NUMERIC(10,4),              -- (R_fund - R_bench) / Tracking Error
    r_squared               NUMERIC(8,4),               -- Pearson R² vs benchmark (0–100 scale)
    upside_capture          NUMERIC(10,4),              -- Fund return / benchmark return in up months (%)
    downside_capture        NUMERIC(10,4),              -- Fund return / benchmark return in down months (%)

    -- ── Peer Scoring ─────────────────────────────────────────────────────────
    consistency_score       NUMERIC(5,2),               -- 0–10 score, percentile-normalised within sub-category

    CONSTRAINT chk_consistency_score CHECK (consistency_score IS NULL OR (consistency_score >= 0 AND consistency_score <= 10)),
    CONSTRAINT chk_r_squared         CHECK (r_squared IS NULL OR (r_squared >= 0 AND r_squared <= 100))
);

COMMENT ON TABLE fund_metrics IS 'Computed quantitative metrics per scheme. One row per scheme per computation cycle.';
COMMENT ON COLUMN fund_metrics.standard_deviation IS 'Annualised sample StdDev of monthly returns. 36-month lookback (min 12).';
COMMENT ON COLUMN fund_metrics.sharpe_ratio IS 'Geometric Sharpe using RBI 91-day T-bill as risk-free rate.';
COMMENT ON COLUMN fund_metrics.beta IS 'Covariance/Variance beta vs benchmark TRI. TER-corrected.';

CREATE INDEX idx_fund_metrics_scheme_code   ON fund_metrics(scheme_code);
CREATE INDEX idx_fund_metrics_computed_at   ON fund_metrics(computed_at DESC);
CREATE INDEX idx_fund_metrics_cagr_1y       ON fund_metrics(cagr_1y DESC NULLS LAST);
CREATE INDEX idx_fund_metrics_sharpe_ratio  ON fund_metrics(sharpe_ratio DESC NULLS LAST);
CREATE INDEX idx_fund_metrics_consistency   ON fund_metrics(consistency_score DESC NULLS LAST);

-- =============================================================================
-- SECTION 4 — AUM DATA
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: aum_daily
-- Daily Assets Under Management (AUM) per scheme — sourced from AMFI Fund Performance API
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS aum_daily (
    id              BIGSERIAL       PRIMARY KEY,
    scheme_code     INTEGER         NOT NULL REFERENCES fund_schemes(scheme_code),
    aum_date        DATE            NOT NULL,
    aum_crores      NUMERIC(18,2)   NOT NULL CHECK (aum_crores >= 0),
    source          VARCHAR(100)    DEFAULT 'AMFI Fund Performance API',
    created_at      TIMESTAMPTZ     DEFAULT NOW(),

    CONSTRAINT uq_aum_daily_scheme_date UNIQUE (scheme_code, aum_date)
);

COMMENT ON TABLE aum_daily IS 'Daily AUM per scheme in Crores (INR). Sourced from AMFI Fund Performance API.';
COMMENT ON COLUMN aum_daily.aum_crores IS 'Assets Under Management in Indian Rupees Crores. 1 Crore = 10 million.';

CREATE INDEX idx_aum_daily_scheme_date ON aum_daily(scheme_code, aum_date DESC);
CREATE INDEX idx_aum_daily_aum_crores  ON aum_daily(aum_crores DESC);

-- =============================================================================
-- SECTION 5 — EXPENSE RATIO (TER)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: ter_history
-- Total Expense Ratio per scheme — sourced from AMFI TER XLSX disclosure
-- Published monthly by AMFI as mandated by SEBI
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ter_history (
    id              BIGSERIAL       PRIMARY KEY,
    scheme_code     INTEGER         NOT NULL REFERENCES fund_schemes(scheme_code),
    ter_date        DATE            NOT NULL,
    ter_percent     NUMERIC(6,4)    NOT NULL CHECK (ter_percent >= 0 AND ter_percent <= 5.0),
    source          VARCHAR(100)    DEFAULT 'AMFI TER XLSX',
    created_at      TIMESTAMPTZ     DEFAULT NOW(),

    CONSTRAINT uq_ter_scheme_date UNIQUE (scheme_code, ter_date)
);

COMMENT ON TABLE ter_history IS 'Total Expense Ratio history per scheme. AMFI publishes this monthly per SEBI mandate.';
COMMENT ON COLUMN ter_history.ter_percent IS 'Annual TER as a percentage of AUM. Direct plans < Regular plans by design.';

CREATE INDEX idx_ter_history_scheme_date ON ter_history(scheme_code, ter_date DESC);

-- =============================================================================
-- SECTION 6 — BENCHMARK DATA
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: benchmarks
-- Benchmark indices used for Beta, Alpha, Capture Ratio computation
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS benchmarks (
    benchmark_id    SERIAL          PRIMARY KEY,
    benchmark_name  VARCHAR(255)    NOT NULL UNIQUE,    -- e.g. 'NIFTY 50 TRI'
    index_code      VARCHAR(50),                        -- NSE/BSE internal code
    description     VARCHAR(500),
    index_family    VARCHAR(100),                       -- NIFTY | SENSEX | BSE | NIFTY Sector
    is_tri          BOOLEAN         DEFAULT TRUE,       -- TRUE = Total Return Index (includes dividends)
    created_at      TIMESTAMPTZ     DEFAULT NOW()
);

COMMENT ON TABLE benchmarks IS 'Index benchmarks used for TRI-based metric computation (Beta, Alpha, Capture Ratios).';
COMMENT ON COLUMN benchmarks.is_tri IS 'TRUE if Total Return Index (includes dividends). Always TRUE in this platform.';

INSERT INTO benchmarks (benchmark_name, description, index_family) VALUES
    ('NIFTY 50 TRI',              'Nifty 50 Total Return Index — large cap universe', 'NIFTY'),
    ('NIFTY 100 TRI',             'Nifty 100 Total Return Index',                      'NIFTY'),
    ('NIFTY 500 TRI',             'Nifty 500 Total Return Index',                      'NIFTY'),
    ('NIFTY MIDCAP 150 TRI',      'Nifty Midcap 150 Total Return Index',               'NIFTY'),
    ('NIFTY SMALLCAP 250 TRI',    'Nifty Smallcap 250 Total Return Index',             'NIFTY'),
    ('NIFTY LARGEMIDCAP 250 TRI', 'Nifty LargeMidcap 250 Total Return Index',          'NIFTY'),
    ('NIFTY 500 MULTICAP 50:25:25 TRI', 'Nifty 500 Multicap 50:25:25 TRI',            'NIFTY'),
    ('NIFTY 500 VALUE 50 TRI',    'Nifty 500 Value 50 Total Return Index',             'NIFTY'),
    ('NIFTY DIVIDEND OPPORTUNITIES 50 TRI', 'Nifty Dividend Opportunities 50 TRI',    'NIFTY'),
    ('NIFTY EQUITY SAVINGS TRI',  'Nifty Equity Savings Total Return Index',           'NIFTY')
ON CONFLICT (benchmark_name) DO NOTHING;

-- -----------------------------------------------------------------------------
-- TABLE: tri_history
-- Daily TRI values for each benchmark — sourced from NSE/BSE APIs
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS tri_history (
    id              BIGSERIAL       PRIMARY KEY,
    benchmark_id    INTEGER         NOT NULL REFERENCES benchmarks(benchmark_id),
    tri_date        DATE            NOT NULL,
    tri_value       NUMERIC(18,4)   NOT NULL CHECK (tri_value > 0),
    source          VARCHAR(50)     DEFAULT 'NSE',
    created_at      TIMESTAMPTZ     DEFAULT NOW(),

    CONSTRAINT uq_tri_date UNIQUE (benchmark_id, tri_date)
);

COMMENT ON TABLE tri_history IS 'Daily Total Return Index values per benchmark. Used for Beta, Alpha, IR, Capture Ratio computation.';

CREATE INDEX idx_tri_history_benchmark_date ON tri_history(benchmark_id, tri_date DESC);

-- -----------------------------------------------------------------------------
-- TABLE: fund_benchmark_mapping
-- Maps each fund scheme to its SEBI-declared benchmark and proxy fallback
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS fund_benchmark_mapping (
    id                      SERIAL          PRIMARY KEY,
    scheme_code             INTEGER         NOT NULL REFERENCES fund_schemes(scheme_code),
    benchmark_id            INTEGER         REFERENCES benchmarks(benchmark_id),
    declared_benchmark_name VARCHAR(255),   -- AMFI-declared benchmark name (may not match available TRI)
    proxy_benchmark_id      INTEGER         REFERENCES benchmarks(benchmark_id),   -- Sub-category fallback
    mapping_source          VARCHAR(50)     DEFAULT 'amfi',     -- 'amfi' | 'proxy'
    updated_at              TIMESTAMPTZ     DEFAULT NOW(),

    CONSTRAINT uq_fund_benchmark UNIQUE (scheme_code)
);

COMMENT ON TABLE fund_benchmark_mapping IS 'Maps funds to their declared benchmark and sub-category proxy fallback.';
COMMENT ON COLUMN fund_benchmark_mapping.proxy_benchmark_id IS 'Used when declared benchmark has no TRI data (composite/foreign indices).';

CREATE INDEX idx_fund_benchmark_mapping_scheme ON fund_benchmark_mapping(scheme_code);

-- =============================================================================
-- SECTION 7 — RISKOMETER
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: riskometer_history
-- SEBI Riskometer labels per scheme — published daily by AMFI
-- Values: Low | Low to Moderate | Moderate | Moderately High | High | Very High
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS riskometer_history (
    id              BIGSERIAL       PRIMARY KEY,
    scheme_code     INTEGER         NOT NULL REFERENCES fund_schemes(scheme_code),
    riskometer_date DATE            NOT NULL,
    risk_level      VARCHAR(50)     NOT NULL,
    source          VARCHAR(50)     DEFAULT 'amfi',     -- 'amfi' | 'computed'
    created_at      TIMESTAMPTZ     DEFAULT NOW(),

    CONSTRAINT chk_risk_level CHECK (risk_level IN (
        'Low', 'Low to Moderate', 'Moderate', 'Moderately High', 'High', 'Very High'
    )),
    CONSTRAINT uq_riskometer_scheme_date UNIQUE (scheme_code, riskometer_date)
);

COMMENT ON TABLE riskometer_history IS 'SEBI Riskometer labels per scheme. AMFI-sourced when available; computed via percentile ranking otherwise.';

CREATE INDEX idx_riskometer_scheme_date ON riskometer_history(scheme_code, riskometer_date DESC);
CREATE INDEX idx_riskometer_risk_level  ON riskometer_history(risk_level);

-- =============================================================================
-- SECTION 8 — INFORMATION RATIOS (AMFI-PUBLISHED)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: information_ratios
-- AMFI-published Information Ratios (not computed) — sourced from Fund Performance API
-- Covers 1Y, 3Y, 5Y, 10Y periods for both Direct and Regular plans
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS information_ratios (
    id              BIGSERIAL       PRIMARY KEY,
    scheme_code     INTEGER         NOT NULL REFERENCES fund_schemes(scheme_code),
    ir_date         DATE            NOT NULL,
    ir_1y_direct    NUMERIC(10,4),
    ir_3y_direct    NUMERIC(10,4),
    ir_5y_direct    NUMERIC(10,4),
    ir_10y_direct   NUMERIC(10,4),
    ir_1y_regular   NUMERIC(10,4),
    ir_3y_regular   NUMERIC(10,4),
    ir_5y_regular   NUMERIC(10,4),
    ir_10y_regular  NUMERIC(10,4),
    source          VARCHAR(100)    DEFAULT 'AMFI Fund Performance API',
    created_at      TIMESTAMPTZ     DEFAULT NOW(),

    CONSTRAINT uq_ir_scheme_date UNIQUE (scheme_code, ir_date)
);

COMMENT ON TABLE information_ratios IS 'AMFI-published Information Ratios (not computed by this platform). Updated daily.';

CREATE INDEX idx_ir_scheme_date ON information_ratios(scheme_code, ir_date DESC);

-- =============================================================================
-- SECTION 9 — RISK FREE RATE
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: risk_free_rate_history
-- RBI 91-day Treasury Bill rates — sourced from CCIL India
-- Used as the risk-free rate in Sharpe, Sortino, and Jensen's Alpha calculations
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS risk_free_rate_history (
    id          SERIAL          PRIMARY KEY,
    rate_date   DATE            NOT NULL UNIQUE,
    rate_pct    NUMERIC(8,4)    NOT NULL CHECK (rate_pct >= 0 AND rate_pct <= 30),
    source      VARCHAR(100)    DEFAULT 'CCIL India (RBI 91-day T-bill)',
    created_at  TIMESTAMPTZ     DEFAULT NOW()
);

COMMENT ON TABLE risk_free_rate_history IS 'RBI 91-day T-bill rates from CCIL India. Risk-free rate for Sharpe/Sortino/Alpha.';
COMMENT ON COLUMN risk_free_rate_history.rate_pct IS 'Annual rate in percentage. Converted to monthly geometric rate for metric computation.';

CREATE INDEX idx_rfr_rate_date ON risk_free_rate_history(rate_date DESC);

-- =============================================================================
-- SECTION 10 — DATA SYNC LOG
-- =============================================================================

-- -----------------------------------------------------------------------------
-- TABLE: sync_log
-- Audit log for all data refresh operations (boot + cron + manual admin syncs)
-- -----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS sync_log (
    id              BIGSERIAL       PRIMARY KEY,
    sync_type       VARCHAR(50)     NOT NULL,           -- 'ter' | 'aum' | 'tri' | 'nav' | 'full_boot'
    triggered_by    VARCHAR(50)     DEFAULT 'cron',     -- 'cron' | 'boot' | 'admin'
    started_at      TIMESTAMPTZ     NOT NULL DEFAULT NOW(),
    completed_at    TIMESTAMPTZ,
    records_processed INTEGER,
    status          VARCHAR(20)     DEFAULT 'running',  -- 'running' | 'success' | 'partial' | 'failed'
    error_message   TEXT,
    metadata        JSONB,                              -- Additional context (phase, counts, etc.)

    CONSTRAINT chk_sync_type   CHECK (sync_type IN ('ter','aum','tri','nav','full_boot','riskometer','ir','rfr')),
    CONSTRAINT chk_sync_status CHECK (status IN ('running','success','partial','failed'))
);

COMMENT ON TABLE sync_log IS 'Audit trail for all data sync operations — boot, cron, and manual admin triggers.';

CREATE INDEX idx_sync_log_sync_type  ON sync_log(sync_type);
CREATE INDEX idx_sync_log_started_at ON sync_log(started_at DESC);
CREATE INDEX idx_sync_log_status     ON sync_log(status);

-- =============================================================================
-- SECTION 11 — VIEWS (Analytical Convenience)
-- =============================================================================

-- -----------------------------------------------------------------------------
-- VIEW: v_fund_latest_metrics
-- Most recent computed metrics per fund, joined with scheme master and AUM
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_fund_latest_metrics AS
SELECT
    fs.scheme_code,
    fs.scheme_name,
    a.amc_name,
    fs.fund_type,
    fs.sub_category,
    fs.plan_type,
    fs.option_type,
    n.nav_date,
    n.nav,
    m.cagr_1y,
    m.cagr_3y,
    m.cagr_5y,
    m.cagr_since_inception,
    m.standard_deviation,
    m.max_drawdown,
    m.max_drawdown_recovery_date,
    m.sharpe_ratio,
    m.sortino_ratio,
    m.calmar_ratio,
    m.beta,
    m.jensens_alpha,
    m.information_ratio,
    m.r_squared,
    m.upside_capture,
    m.downside_capture,
    m.consistency_score,
    m.risk_level,
    m.risk_level_source,
    m.rolling_1y_positive_pct,
    m.rolling_3y_median,
    t.ter_percent,
    au.aum_crores,
    bm.declared_benchmark_name,
    m.computed_at
FROM fund_schemes fs
JOIN amcs a ON fs.amc_id = a.amc_id
LEFT JOIN LATERAL (
    SELECT * FROM nav_daily nd WHERE nd.scheme_code = fs.scheme_code ORDER BY nav_date DESC LIMIT 1
) n ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM ter_history th WHERE th.scheme_code = fs.scheme_code ORDER BY ter_date DESC LIMIT 1
) t ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM aum_daily ad WHERE ad.scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
) au ON TRUE
LEFT JOIN fund_benchmark_mapping bm ON bm.scheme_code = fs.scheme_code
WHERE fs.is_active = TRUE;

COMMENT ON VIEW v_fund_latest_metrics IS 'Latest metrics per active fund — primary view for API responses.';

-- -----------------------------------------------------------------------------
-- VIEW: v_category_summary
-- Category-level aggregated statistics
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW v_category_summary AS
SELECT
    fs.fund_type,
    fs.sub_category,
    COUNT(*)                                    AS scheme_count,
    COUNT(*) FILTER (WHERE fs.plan_type='Direct')   AS direct_count,
    COUNT(*) FILTER (WHERE fs.plan_type='Regular')  AS regular_count,
    ROUND(AVG(m.cagr_1y)::NUMERIC, 2)          AS avg_cagr_1y,
    ROUND(AVG(m.cagr_3y)::NUMERIC, 2)          AS avg_cagr_3y,
    ROUND(AVG(m.cagr_5y)::NUMERIC, 2)          AS avg_cagr_5y,
    ROUND(AVG(m.sharpe_ratio)::NUMERIC, 4)     AS avg_sharpe,
    ROUND(AVG(m.standard_deviation)::NUMERIC, 2) AS avg_std_dev,
    ROUND(SUM(au.aum_crores)::NUMERIC, 0)      AS total_aum_crores,
    ROUND(AVG(t.ter_percent)::NUMERIC, 4)      AS avg_ter_pct
FROM fund_schemes fs
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm WHERE fm.scheme_code = fs.scheme_code ORDER BY computed_at DESC LIMIT 1
) m ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM aum_daily ad WHERE ad.scheme_code = fs.scheme_code ORDER BY aum_date DESC LIMIT 1
) au ON TRUE
LEFT JOIN LATERAL (
    SELECT * FROM ter_history th WHERE th.scheme_code = fs.scheme_code ORDER BY ter_date DESC LIMIT 1
) t ON TRUE
WHERE fs.is_active = TRUE
GROUP BY fs.fund_type, fs.sub_category
ORDER BY fs.fund_type, total_aum_crores DESC NULLS LAST;

COMMENT ON VIEW v_category_summary IS 'Category and sub-category level aggregated metrics and AUM.';

-- =============================================================================
-- SECTION 12 — FUNCTIONS
-- =============================================================================

-- -----------------------------------------------------------------------------
-- FUNCTION: get_fund_percentile(scheme_code, metric_name)
-- Returns the within-sub-category percentile rank for a given metric
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION get_fund_percentile(
    p_scheme_code   INTEGER,
    p_metric        TEXT
) RETURNS NUMERIC AS $$
DECLARE
    v_sub_category  TEXT;
    v_percentile    NUMERIC;
BEGIN
    SELECT sub_category INTO v_sub_category
    FROM fund_schemes WHERE scheme_code = p_scheme_code;

    IF v_sub_category IS NULL THEN RETURN NULL; END IF;

    EXECUTE format(
        'SELECT PERCENT_RANK() OVER (ORDER BY %I NULLS LAST)
         FROM v_fund_latest_metrics
         WHERE sub_category = $1 AND scheme_code = $2',
        p_metric
    ) INTO v_percentile
    USING v_sub_category, p_scheme_code;

    RETURN ROUND((v_percentile * 100)::NUMERIC, 2);
END;
$$ LANGUAGE plpgsql STABLE;

COMMENT ON FUNCTION get_fund_percentile IS 'Returns within-sub-category percentile rank (0–100) for a fund on a given metric.';

-- =============================================================================
-- END OF SCHEMA
-- =============================================================================
--
-- Migration notes:
--   1. Run this script against a fresh PostgreSQL 14+ database
--   2. Run sql/queries.sql to verify the schema with sample analytical queries
--   3. ETL from JSON files:
--        data/aum-data.json      → aum_daily
--        data/benchmark-data.json → fund_benchmark_mapping
--        data/ir-data.json       → information_ratios
--        data/riskometer-data.json → riskometer_history
--        data/ter-data.json      → ter_history
--        data/tri-data.json      → tri_history
--        (computed metrics)      → fund_metrics
-- =============================================================================
