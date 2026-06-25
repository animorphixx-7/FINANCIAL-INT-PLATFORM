# Database Design Document

## Financial Intelligence Platform
### Mutual Fund Analytics & Performance Evaluation System

---

| Field | Details |
|---|---|
| **Document Type** | Database Design |
| **Target RDBMS** | PostgreSQL 14+ |
| **Current Storage** | JSON flat-files (migration target) |
| **Schema File** | `sql/schema.sql` |
| **Queries File** | `sql/queries.sql` |
| **Author** | Kaushik Jadhav — Data Analyst Intern |
| **Version** | 2.0.0 |

---

## Table of Contents

1. [Current Storage Architecture](#1-current-storage-architecture)
2. [Relational Schema Design](#2-relational-schema-design)
3. [Entity-Relationship Diagram](#3-entity-relationship-diagram)
4. [Table Definitions](#4-table-definitions)
5. [Indexes and Performance](#5-indexes-and-performance)
6. [Views and Functions](#6-views-and-functions)
7. [Data Flow and ETL Map](#7-data-flow-and-etl-map)
8. [Design Decisions](#8-design-decisions)
9. [Migration Plan](#9-migration-plan)
10. [Query Performance Notes](#10-query-performance-notes)

---

## 1. Current Storage Architecture

The platform currently uses a **three-tier JSON flat-file + in-memory** storage model:

### Tier 1 — In-Memory (Runtime State)

`shared/appState.js` holds all fund data in memory during the server's lifetime:

| State Object | Type | Contents |
|---|---|---|
| `allFunds` | `Array<Fund>` | All ~9,100 enriched fund objects |
| `fundsByCode` | `Object<schemeCode, Fund>` | O(1) lookup by AMFI scheme code |
| `categorySummary` | `Object` | Category/sub-category counts |
| `fundBenchmarkTRIs` | `Object<schemeCode, TRI[]>` | TRI series per fund |
| `dataReady` | `boolean` | Boot completion flag |
| `loadingProgress` | `Object` | Boot phase and progress |

### Tier 2 — Per-Scheme Disk Cache

Each fund's NAV history is cached as `cache/<schemeCode>.json`. Format:

```json
{
  "meta": { "fund_house": "...", "scheme_name": "..." },
  "data": [
    { "date": "24-Jun-2026", "nav": "62.84" },
    ...
  ],
  "cachedAt": 1750000000000
}
```

Cache TTL: 24 hours. On cache miss, data is fetched from mfapi.in.

### Tier 3 — Persistent JSON Stores

Six JSON files in `data/` hold enrichment data refreshed by cron jobs:

| File | Contents | Size | Refresh |
|---|---|---|---|
| `aum-data.json` | `normalizedName → AUM (Cr)` | ~2MB | Daily 09:30 IST |
| `benchmark-data.json` | `normalizedName → benchmarkName` | ~1MB | Quarterly |
| `ir-data.json` | `normalizedName → {ir1y, ir3y, ...}` | ~4MB | Daily 09:30 IST |
| `riskometer-data.json` | `normalizedName → riskLevel` | ~600KB | Daily 09:30 IST |
| `ter-data.json` | `normalizedName → terPercent` | ~500KB | Daily 09:00 IST |
| `tri-data.json` | `benchmarkName → [{date, nav}]` | ~14MB | Daily 09:31 IST |

### Limitations of Current Approach

| Limitation | Impact |
|---|---|
| No persistent query capability | Cannot run analytical queries without loading all data into memory |
| No historical metric tracking | Only the latest computed metrics are stored per fund |
| No AUM time-series | Only the most recent AUM is available (no trend analysis) |
| Memory-bounded | All ~9,100 funds must fit in Node.js heap |
| No concurrent write safety | JSON file writes can corrupt if two processes write simultaneously |
| No audit trail | No history of sync operations or data changes |

---

## 2. Relational Schema Design

The PostgreSQL schema in `sql/schema.sql` resolves all the above limitations. It is the **migration target** for a production deployment.

### Schema Principles

1. **3NF normalisation**: No repeating groups, no partial dependencies, no transitive dependencies.
2. **Temporal data**: AUM, TER, NAV, Riskometer, and metrics are all stored as time-series — enabling trend analysis.
3. **Referential integrity**: All foreign keys are enforced at the database level.
4. **Constraint validation**: CHECK constraints enforce domain rules (e.g., risk level enum values, non-negative AUM).
5. **Performance-first indexing**: Every query pattern in `sql/queries.sql` is covered by an index.
6. **Audit trail**: The `sync_log` table provides a full history of every data sync operation.

### Tables Summary

| Table | Purpose | Rows (Est.) |
|---|---|---|
| `amcs` | Asset Management Companies | ~50 |
| `fund_schemes` | Fund scheme master data | ~9,100 |
| `nav_daily` | Daily NAV history per scheme | ~50M+ |
| `fund_metrics` | Computed metrics (versioned) | ~9,100 per refresh cycle |
| `aum_daily` | Daily AUM per fund | ~4,000 per day |
| `ter_history` | Monthly TER per fund | ~9,000 per month |
| `benchmarks` | Index benchmark definitions | ~50 |
| `tri_history` | Daily TRI values per benchmark | ~500K+ |
| `fund_benchmark_mapping` | Fund ↔ benchmark mapping | ~9,100 |
| `riskometer_history` | Daily SEBI Riskometer per fund | ~4,000 per day |
| `information_ratios` | AMFI-published IRs (versioned) | ~4,000 per refresh |
| `risk_free_rate_history` | Daily RBI T-bill rates | ~365 per year |
| `sync_log` | Data sync audit log | Unbounded |

---

## 3. Entity-Relationship Diagram

```mermaid
erDiagram
    AMCs {
        int     amc_id          PK
        varchar amc_name        UK
        varchar amc_code
        varchar sebi_reg_no
        varchar website
    }

    FUND_SCHEMES {
        int     scheme_code     PK
        varchar isin_growth
        varchar isin_idcw
        varchar scheme_name
        int     amc_id          FK
        varchar fund_type
        varchar sub_category
        varchar plan_type
        varchar option_type
        bool    is_active
        date    launch_date
    }

    NAV_DAILY {
        bigint  id              PK
        int     scheme_code     FK
        date    nav_date
        numeric nav
        numeric repurchase_price
        numeric sale_price
        varchar source
    }

    FUND_METRICS {
        bigint  id              PK
        int     scheme_code     FK
        timestamptz computed_at
        numeric cagr_1y
        numeric cagr_3y
        numeric cagr_5y
        numeric cagr_since_inception
        numeric standard_deviation
        numeric max_drawdown
        date    max_drawdown_peak_date
        date    max_drawdown_trough_date
        date    max_drawdown_recovery_date
        varchar risk_level
        numeric sharpe_ratio
        numeric sortino_ratio
        numeric calmar_ratio
        numeric beta
        numeric jensens_alpha
        numeric information_ratio
        numeric r_squared
        numeric upside_capture
        numeric downside_capture
        numeric consistency_score
        numeric rolling_3y_median
        numeric rolling_1y_positive_pct
    }

    AUM_DAILY {
        bigint  id              PK
        int     scheme_code     FK
        date    aum_date
        numeric aum_crores
    }

    TER_HISTORY {
        bigint  id              PK
        int     scheme_code     FK
        date    ter_date
        numeric ter_percent
    }

    BENCHMARKS {
        int     benchmark_id    PK
        varchar benchmark_name  UK
        varchar index_code
        bool    is_tri
    }

    TRI_HISTORY {
        bigint  id              PK
        int     benchmark_id    FK
        date    tri_date
        numeric tri_value
    }

    FUND_BENCHMARK_MAPPING {
        int     id              PK
        int     scheme_code     FK
        int     benchmark_id    FK
        varchar declared_benchmark_name
        int     proxy_benchmark_id FK
        varchar mapping_source
    }

    RISKOMETER_HISTORY {
        bigint  id              PK
        int     scheme_code     FK
        date    riskometer_date
        varchar risk_level
        varchar source
    }

    INFORMATION_RATIOS {
        bigint  id              PK
        int     scheme_code     FK
        date    ir_date
        numeric ir_1y_direct
        numeric ir_3y_direct
        numeric ir_5y_direct
        numeric ir_10y_direct
        numeric ir_1y_regular
        numeric ir_3y_regular
        numeric ir_5y_regular
        numeric ir_10y_regular
    }

    RISK_FREE_RATE_HISTORY {
        int     id              PK
        date    rate_date       UK
        numeric rate_pct
        varchar source
    }

    SYNC_LOG {
        bigint  id              PK
        varchar sync_type
        varchar triggered_by
        timestamptz started_at
        timestamptz completed_at
        int     records_processed
        varchar status
        text    error_message
        jsonb   metadata
    }

    AMCs                    ||--o{ FUND_SCHEMES            : "manages"
    FUND_SCHEMES            ||--o{ NAV_DAILY               : "has NAV"
    FUND_SCHEMES            ||--o{ FUND_METRICS            : "has metrics"
    FUND_SCHEMES            ||--o{ AUM_DAILY               : "has AUM"
    FUND_SCHEMES            ||--o{ TER_HISTORY             : "has TER"
    FUND_SCHEMES            ||--|| FUND_BENCHMARK_MAPPING  : "maps to"
    FUND_SCHEMES            ||--o{ RISKOMETER_HISTORY      : "has riskometer"
    FUND_SCHEMES            ||--o{ INFORMATION_RATIOS      : "has IR"
    BENCHMARKS              ||--o{ TRI_HISTORY             : "has TRI"
    BENCHMARKS              ||--o{ FUND_BENCHMARK_MAPPING  : "used by (declared)"
    BENCHMARKS              ||--o{ FUND_BENCHMARK_MAPPING  : "used by (proxy)"
```

---

## 4. Table Definitions

### 4.1 `amcs` — Asset Management Companies

| Column | Type | Nullable | Constraint | Description |
|---|---|---|---|---|
| `amc_id` | `SERIAL` | No | `PRIMARY KEY` | Auto-increment surrogate key |
| `amc_name` | `VARCHAR(255)` | No | `UNIQUE` | Full AMC name as per AMFI |
| `amc_code` | `VARCHAR(20)` | Yes | — | AMFI internal AMC code |
| `sebi_reg_no` | `VARCHAR(50)` | Yes | — | SEBI registration number |
| `website` | `VARCHAR(255)` | Yes | — | Corporate website URL |
| `created_at` | `TIMESTAMPTZ` | No | `DEFAULT NOW()` | Record creation timestamp |
| `updated_at` | `TIMESTAMPTZ` | No | `DEFAULT NOW()` | Last update timestamp |

### 4.2 `fund_schemes` — Fund Master Data

| Column | Type | Nullable | Constraint | Description |
|---|---|---|---|---|
| `scheme_code` | `INTEGER` | No | `PRIMARY KEY` | AMFI scheme code (5–6 digits) |
| `isin_growth` | `VARCHAR(20)` | Yes | — | ISIN for Growth option |
| `isin_idcw` | `VARCHAR(20)` | Yes | — | ISIN for IDCW option |
| `scheme_name` | `VARCHAR(500)` | No | — | Full scheme name from AMFI feed |
| `amc_id` | `INTEGER` | No | `FK → amcs` | Asset management company |
| `fund_type` | `VARCHAR(50)` | No | `CHECK` | Equity / Debt / Hybrid / Solution Oriented / Other |
| `sub_category` | `VARCHAR(100)` | Yes | — | SEBI sub-category |
| `scheme_category` | `VARCHAR(200)` | Yes | — | AMFI long-form category |
| `plan_type` | `VARCHAR(20)` | No | `CHECK` | Direct / Regular |
| `option_type` | `VARCHAR(20)` | No | `CHECK` | Growth / IDCW |
| `is_active` | `BOOLEAN` | No | `DEFAULT TRUE` | False if fund is wound up |
| `launch_date` | `DATE` | Yes | — | Scheme launch / NFO close date |

### 4.3 `nav_daily` — NAV Time Series

| Column | Type | Nullable | Constraint | Description |
|---|---|---|---|---|
| `id` | `BIGSERIAL` | No | `PRIMARY KEY` | Auto-increment |
| `scheme_code` | `INTEGER` | No | `FK → fund_schemes` | Fund reference |
| `nav_date` | `DATE` | No | — | NAV date |
| `nav` | `NUMERIC(18,4)` | No | `CHECK > 0` | NAV in INR |
| `repurchase_price` | `NUMERIC(18,4)` | Yes | — | Redemption price |
| `sale_price` | `NUMERIC(18,4)` | Yes | — | Purchase price |
| `source` | `VARCHAR(50)` | No | `DEFAULT 'mfapi.in'` | Data source label |
| | | | `UNIQUE(scheme_code, nav_date)` | One row per fund per date |

### 4.4 `fund_metrics` — Computed Analytics

This table uses a **versioned / append-only** pattern — a new row is inserted every time metrics are recomputed. Queries use `LATERAL + ORDER BY computed_at DESC LIMIT 1` to get the latest values. This enables historical comparison of how metrics evolve over time.

| Column | Type | Nullable | Description |
|---|---|---|---|
| `scheme_code` | `INTEGER` | No | Fund reference |
| `computed_at` | `TIMESTAMPTZ` | No | When metrics were computed |
| `cagr_1y` – `cagr_since_inception` | `NUMERIC(10,4)` | Yes | Return metrics (%) |
| `standard_deviation` | `NUMERIC(10,4)` | Yes | Annualised volatility (%) |
| `max_drawdown` | `NUMERIC(10,4)` | Yes | Max drawdown (%, negative) |
| `max_drawdown_peak/trough/recovery_date` | `DATE` | Yes | Drawdown key dates |
| `risk_level` | `VARCHAR(50)` | Yes | SEBI Riskometer label |
| `risk_level_source` | `VARCHAR(20)` | Yes | `'amfi'` or `'computed'` |
| `sharpe_ratio` | `NUMERIC(10,4)` | Yes | Sharpe Ratio |
| `sortino_ratio` | `NUMERIC(10,4)` | Yes | Sortino Ratio |
| `calmar_ratio` | `NUMERIC(10,4)` | Yes | Calmar Ratio |
| `beta` | `NUMERIC(10,4)` | Yes | Beta vs benchmark TRI |
| `jensens_alpha` | `NUMERIC(10,4)` | Yes | Jensen's Alpha (%) |
| `information_ratio` | `NUMERIC(10,4)` | Yes | Information Ratio |
| `r_squared` | `NUMERIC(8,4)` | Yes | R² (0–100 scale) |
| `upside_capture` | `NUMERIC(10,4)` | Yes | Upside Capture Ratio (%) |
| `downside_capture` | `NUMERIC(10,4)` | Yes | Downside Capture Ratio (%) |
| `consistency_score` | `NUMERIC(5,2)` | Yes | 0–10, peer-normalised |
| `rolling_*` | `NUMERIC(10,4)` | Yes | Rolling return statistics |

### 4.5 `benchmarks` — Index Reference

| Column | Type | Nullable | Description |
|---|---|---|---|
| `benchmark_id` | `SERIAL` | No | Surrogate key |
| `benchmark_name` | `VARCHAR(255)` | No | e.g. `NIFTY 50 TRI` (UNIQUE) |
| `index_code` | `VARCHAR(50)` | Yes | NSE/BSE internal code |
| `index_family` | `VARCHAR(100)` | Yes | NIFTY / SENSEX / BSE |
| `is_tri` | `BOOLEAN` | No | Always `TRUE` in this platform |

Seeded with 10 core benchmarks at schema creation; additional benchmarks inserted during TRI sync.

### 4.6 `sync_log` — Audit Trail

| Column | Type | Nullable | Description |
|---|---|---|---|
| `sync_type` | `VARCHAR(50)` | No | `ter / aum / tri / nav / full_boot` |
| `triggered_by` | `VARCHAR(50)` | No | `cron / boot / admin` |
| `started_at` | `TIMESTAMPTZ` | No | Sync start time |
| `completed_at` | `TIMESTAMPTZ` | Yes | Sync end time (null if running/failed) |
| `records_processed` | `INTEGER` | Yes | Count of records updated |
| `status` | `VARCHAR(20)` | No | `running / success / partial / failed` |
| `error_message` | `TEXT` | Yes | Error details on failure |
| `metadata` | `JSONB` | Yes | Arbitrary context (phases, sub-counts) |

---

## 5. Indexes and Performance

### Primary Indexes

All tables have appropriate primary keys (integer or bigserial). Primary key indexes are created automatically by PostgreSQL.

### Secondary Indexes

```sql
-- fund_schemes: most common filter patterns
CREATE INDEX idx_fund_schemes_fund_type     ON fund_schemes(fund_type);
CREATE INDEX idx_fund_schemes_sub_category  ON fund_schemes(sub_category);
CREATE INDEX idx_fund_schemes_amc_id        ON fund_schemes(amc_id);
CREATE INDEX idx_fund_schemes_plan_type     ON fund_schemes(plan_type);
CREATE INDEX idx_fund_schemes_is_active     ON fund_schemes(is_active);

-- nav_daily: time-series lookups (composite index — schemeCode + date DESC)
CREATE INDEX idx_nav_daily_scheme_date      ON nav_daily(scheme_code, nav_date DESC);
CREATE INDEX idx_nav_daily_nav_date         ON nav_daily(nav_date);

-- fund_metrics: latest metrics lookup + sort-by metric patterns
CREATE INDEX idx_fund_metrics_scheme_code   ON fund_metrics(scheme_code);
CREATE INDEX idx_fund_metrics_computed_at   ON fund_metrics(computed_at DESC);
CREATE INDEX idx_fund_metrics_cagr_1y       ON fund_metrics(cagr_1y DESC NULLS LAST);
CREATE INDEX idx_fund_metrics_sharpe_ratio  ON fund_metrics(sharpe_ratio DESC NULLS LAST);
CREATE INDEX idx_fund_metrics_consistency   ON fund_metrics(consistency_score DESC NULLS LAST);

-- aum_daily: latest AUM per fund
CREATE INDEX idx_aum_daily_scheme_date      ON aum_daily(scheme_code, aum_date DESC);
CREATE INDEX idx_aum_daily_aum_crores       ON aum_daily(aum_crores DESC);

-- tri_history: benchmark time-series
CREATE INDEX idx_tri_history_benchmark_date ON tri_history(benchmark_id, tri_date DESC);

-- riskometer: latest label per fund
CREATE INDEX idx_riskometer_scheme_date     ON riskometer_history(scheme_code, riskometer_date DESC);
CREATE INDEX idx_riskometer_risk_level      ON riskometer_history(risk_level);

-- sync_log: monitoring queries
CREATE INDEX idx_sync_log_sync_type         ON sync_log(sync_type);
CREATE INDEX idx_sync_log_started_at        ON sync_log(started_at DESC);
```

### Expected Query Performance (PostgreSQL 14, ~9,100 funds)

| Query Pattern | Expected Execution Time |
|---|---|
| `SELECT * FROM fund_schemes WHERE scheme_code = $1` | < 1ms (PK lookup) |
| Latest NAV for one fund | < 2ms (composite index) |
| All funds with latest metrics (LATERAL join) | 50–200ms (full scan, index-assisted) |
| Top 20 by Sharpe Ratio (filtered by type) | 5–15ms |
| Rolling return for one fund (computation) | In-app; single row fetch < 2ms |
| Category summary aggregation | 100–300ms (sequential scan; use materialised view for high-traffic) |

### Materialised View Recommendation (Production)

For the category summary and top-fund leaderboard queries, a materialised view with hourly refresh is recommended:

```sql
CREATE MATERIALIZED VIEW mv_fund_leaderboard AS
SELECT ... FROM v_fund_latest_metrics ORDER BY consistency_score DESC;

CREATE UNIQUE INDEX ON mv_fund_leaderboard (scheme_code);

-- Refresh hourly (or after each sync)
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_fund_leaderboard;
```

---

## 6. Views and Functions

### View: `v_fund_latest_metrics`

The primary view for API responses. Joins `fund_schemes`, `amcs`, and the latest row from each of the five time-series tables using `LATERAL` subqueries. This avoids complex application-layer joins and lets the database handle the "latest record per fund" pattern efficiently.

```sql
-- Usage
SELECT * FROM v_fund_latest_metrics WHERE fund_type = 'Equity' AND plan_type = 'Direct';
```

### View: `v_category_summary`

Aggregated statistics per (fund_type, sub_category) pair. Returns average CAGRs, Sharpe, total AUM, and fund counts.

```sql
-- Usage
SELECT * FROM v_category_summary ORDER BY total_aum_crores DESC;
```

### Function: `get_fund_percentile(scheme_code, metric_name)`

Returns the within-sub-category percentile rank for any numeric metric field. Used in peer comparison and Consistency Score derivation.

```sql
-- Usage: What is fund 120503's Sharpe Ratio percentile within Large Cap?
SELECT get_fund_percentile(120503, 'sharpe_ratio');
-- Returns: 78.50 (78th percentile)
```

---

## 7. Data Flow and ETL Map

### Current JSON → PostgreSQL Mapping

| JSON Source | Table Target | Key Mapping |
|---|---|---|
| AMFI NAV feed (parsed) | `fund_schemes` | `scheme_code` (natural key) |
| `cache/<code>.json` → `data` array | `nav_daily` | `scheme_code` + `nav_date` |
| `data/aum-data.json` | `aum_daily` | `normalizedName` → `scheme_code` via fuzzy match |
| `data/benchmark-data.json` | `fund_benchmark_mapping` | `normalizedName` → `scheme_code` |
| `data/ir-data.json` | `information_ratios` | `normalizedName` → `scheme_code` |
| `data/riskometer-data.json` | `riskometer_history` | `normalizedName` → `scheme_code` |
| `data/ter-data.json` | `ter_history` | `normalizedName` → `scheme_code` |
| `data/tri-data.json` | `tri_history` | `benchmarkName` → `benchmark_id` |
| Computed metrics (in-memory) | `fund_metrics` | `scheme_code` |

### ETL Strategy

The migration ETL should follow this order to respect foreign key dependencies:

```
1. amcs              ← Extract unique AMC names from fund_schemes data
2. fund_schemes      ← AMFI NAV feed (all ~9,100 schemes)
3. benchmarks        ← Seed list + additional from tri-data.json keys
4. fund_benchmark_mapping ← benchmark-data.json + proxy mapping
5. nav_daily         ← All cache/<code>.json files (parallel load)
6. ter_history       ← ter-data.json
7. aum_daily         ← aum-data.json
8. riskometer_history ← riskometer-data.json
9. information_ratios ← ir-data.json
10. tri_history       ← tri-data.json
11. fund_metrics      ← Computed in-memory metrics (export + insert)
12. risk_free_rate_history ← Single current rate (seed)
```

---

## 8. Design Decisions

### 8.1 Why INTEGER primary key for `fund_schemes` (not SERIAL)?

AMFI scheme codes are the industry-standard identifier. Every AMFI publication, mfapi.in, and downstream system references funds by their AMFI code. Using the natural key directly eliminates the need for a JOIN to resolve surrogate-to-natural mappings in every query.

Risks mitigated: AMFI codes are stable once assigned (they are not reused). There is no risk of collision. The range (5–6 digits) is well within INTEGER bounds.

### 8.2 Why append-only `fund_metrics` (not UPDATE)?

Metrics change every time NAV history is extended. Storing only the latest value would lose the ability to:
- Compare how a fund's Sharpe Ratio evolved over different market cycles
- Debug metric computation issues by comparing old vs. new computed values
- Build a "metrics change" alert system

The cost is storage (one row per fund per boot cycle, ~9,100 rows/day). With 365 days/year, this is ~3.3M rows/year — trivial for PostgreSQL.

### 8.3 Why NUMERIC for financial values (not FLOAT)?

`FLOAT` (IEEE 754 double) introduces binary rounding errors that are unacceptable in financial calculations. For example, `0.1 + 0.2` in IEEE 754 is not exactly `0.3`. PostgreSQL `NUMERIC(precision, scale)` uses exact decimal arithmetic, ensuring results like `14.2%` are stored exactly and not as `14.199999999999998`.

### 8.4 Why store `risk_level_source` in `fund_metrics`?

There are two sources for the SEBI Riskometer label:
- `'amfi'`: The official AMFI-published label (from the Fund Performance API)
- `'computed'`: Derived by the platform using within-category standard deviation percentile ranking

A consumer of the data needs to know which source applies to correctly interpret the label. A fund showing "Moderate" from AMFI is different from "Moderate" computed by the platform.

### 8.5 Why a `sync_log` table?

The JSON flat-file approach has no audit trail. The `sync_log` table provides:
- Visibility into when each data source was last successfully refreshed
- Root cause analysis for data quality issues (e.g., "TRI was not synced for 3 days")
- Monitoring hook for alerting (e.g., `status = 'failed'` in the last 2 days)

### 8.6 Why `TIMESTAMPTZ` everywhere for timestamps?

India's mutual fund market is IST-only, but the server may run in UTC or any timezone. `TIMESTAMPTZ` stores the moment in time (UTC internally) and converts on display. `TIMESTAMP WITHOUT TIME ZONE` would silently produce wrong results if the server's timezone changes.

### 8.7 Why `VARCHAR` for `schemeName` (not TEXT)?

The AMFI scheme name format is `<FundName> - <PlanType> Plan - <OptionType>`. The longest observed name in the AMFI feed is ~240 characters. Using `VARCHAR(500)` provides a reasonable upper bound while allowing PostgreSQL to use inline storage (avoiding TOAST for typical values), which speeds up index scans on scheme name.

### 8.8 Fuzzy Name Matching Caveat

The current JSON data sources (aum-data.json, ter-data.json, etc.) use scheme names as keys — not AMFI scheme codes. This is a limitation of the AMFI Fund Performance API, which does not return scheme codes.

The platform resolves this via `normalizedName` matching (lowercased, stripped of spaces and special characters). The PostgreSQL migration must implement the same normalisation logic as an ETL transformation:

```sql
-- Example normalisation function for ETL
CREATE OR REPLACE FUNCTION normalize_fund_name(name TEXT) RETURNS TEXT AS $$
    SELECT LOWER(REGEXP_REPLACE(name, '[^a-z0-9]', '', 'gi'))
$$ LANGUAGE SQL IMMUTABLE;
```

Match rate is approximately 95% for Direct Growth schemes. The remaining 5% require manual reconciliation or are covered by the sub-category proxy benchmark fallback.

---

## 9. Migration Plan

### Phase 1 — Schema Setup

```bash
# Create database
createdb financial_intelligence_platform

# Apply schema
psql -d financial_intelligence_platform -f sql/schema.sql

# Verify
psql -d financial_intelligence_platform -c "\dt"
```

### Phase 2 — ETL Pipeline

Write a Node.js ETL script (`scripts/migrate_to_postgres.js`) that:

1. Reads each JSON data file
2. Normalises field names (camelCase → snake_case)
3. Resolves `normalizedName → schemeCode` mapping using the fund_schemes table
4. Bulk-inserts using PostgreSQL `COPY` or `INSERT ... ON CONFLICT DO NOTHING`

### Phase 3 — NAV History Migration

NAV history is the largest dataset. Use streaming + batch inserts:

```javascript
// Pseudocode
for each file in cache/*.json:
    const data = JSON.parse(readFile(file))
    const rows = data.data.map(d => [schemeCode, parseDate(d.date), d.nav])
    await pgClient.query(
        'INSERT INTO nav_daily (scheme_code, nav_date, nav) VALUES ... ON CONFLICT DO NOTHING',
        rows
    )
```

### Phase 4 — Application Layer Update

Update the application to use PostgreSQL for:
- Boot sequence: Load from DB instead of JSON files
- Metrics save: INSERT into `fund_metrics` after computation
- Sync jobs: INSERT into time-series tables; log to `sync_log`

The REST API layer (`routes/api.js`) does not need changes — it reads from `shared/appState.js` which can be populated from either JSON files or the database.

### Phase 5 — Validation

```sql
-- Verify row counts match JSON sources
SELECT COUNT(*) FROM fund_schemes;          -- Should be ~9,100
SELECT COUNT(DISTINCT scheme_code) FROM nav_daily; -- Should be ~7,000+
SELECT COUNT(*) FROM fund_metrics;          -- Should be ~9,100 (latest cycle)
SELECT COUNT(*) FROM tri_history;           -- Should be ~500,000+
```

---

## 10. Query Performance Notes

### LATERAL Join Pattern (used in all views)

The `LATERAL` join pattern is used to get "the latest row per fund" from time-series tables:

```sql
-- This is the correct, index-friendly pattern
LEFT JOIN LATERAL (
    SELECT * FROM fund_metrics fm
    WHERE fm.scheme_code = fs.scheme_code
    ORDER BY computed_at DESC
    LIMIT 1
) m ON TRUE
```

This uses the `idx_fund_metrics_scheme_code` index + `computed_at DESC` ordering. PostgreSQL executes this as one index scan per fund row — O(n) in the number of funds.

**Do not use** a subquery with `MAX(computed_at)` followed by a JOIN — this pattern causes a full table scan on `fund_metrics`.

### Pagination

For the `/api/funds` equivalent SQL query, use keyset pagination for large datasets:

```sql
-- Page 1
SELECT ... FROM v_fund_latest_metrics
WHERE fund_type = 'Equity' AND plan_type = 'Direct'
ORDER BY sharpe_ratio DESC NULLS LAST, scheme_code ASC
LIMIT 20;

-- Next page (keyset — avoid OFFSET for large pages)
SELECT ... FROM v_fund_latest_metrics
WHERE fund_type = 'Equity' AND plan_type = 'Direct'
  AND (sharpe_ratio, scheme_code) < (0.87, 120503)  -- Last values from prev page
ORDER BY sharpe_ratio DESC NULLS LAST, scheme_code ASC
LIMIT 20;
```

The current implementation uses `OFFSET` pagination which is acceptable at this scale but should be replaced with keyset pagination for production.

### JSONB for Flexible Metadata

The `sync_log.metadata` column uses `JSONB` for flexible key-value pairs. For example:

```json
{
  "phase": "computing_metrics",
  "funds_processed": 847,
  "funds_skipped_insufficient_data": 142,
  "tri_matches": 641,
  "tri_proxy_used": 206
}
```

This avoids schema changes every time a new operational metric is tracked. Standard GIN indexes on JSONB are available if these fields are frequently queried:

```sql
CREATE INDEX idx_sync_log_metadata ON sync_log USING GIN (metadata);
```

---

*Document prepared by Kaushik Jadhav — Data Analyst Intern*
*Financial Intelligence Platform v2.0.0 — June 2026*
