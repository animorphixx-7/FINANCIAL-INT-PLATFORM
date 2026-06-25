# API Documentation

## Financial Intelligence Platform
### Mutual Fund Analytics & Performance Evaluation System

---

| Field | Details |
|---|---|
| **Base URL** | `http://localhost:3001` |
| **API Prefix** | `/api` |
| **Protocol** | HTTP/1.1 |
| **Format** | JSON (all responses) |
| **Rate Limit** | 200 requests / minute / IP |
| **Authentication** | None (public endpoints) · `X-Admin-Secret` header (admin endpoints) |
| **Version** | 2.0.0 |

---

## Table of Contents

1. [Overview](#1-overview)
2. [Authentication](#2-authentication)
3. [Rate Limiting](#3-rate-limiting)
4. [Error Handling](#4-error-handling)
5. [Public Endpoints](#5-public-endpoints)
   - [GET /api/status](#51-get-apistatus)
   - [GET /api/categories](#52-get-apicategories)
   - [GET /api/funds](#53-get-apifunds)
   - [GET /api/fund/:schemeCode](#54-get-apifundschemecode)
   - [GET /api/fund/:schemeCode/nav-history](#55-get-apifundschemecodenav-history)
   - [GET /api/compare](#56-get-apicompare)
   - [GET /api/search](#57-get-apisearch)
6. [Admin Endpoints](#6-admin-endpoints)
   - [GET /admin/sync-ter](#61-get-adminsync-ter)
   - [GET /admin/sync-aum](#62-get-adminsync-aum)
   - [GET /admin/sync-tri](#63-get-adminsync-tri)
7. [Fund Object Schema](#7-fund-object-schema)
8. [Metrics Reference](#8-metrics-reference)
9. [Enumerated Values](#9-enumerated-values)
10. [Usage Examples](#10-usage-examples)

---

## 1. Overview

The Financial Intelligence Platform REST API provides programmatic access to computed mutual fund analytics for all AMFI-listed schemes in India. The API is served by an Express.js server that loads and enriches ~9,100 fund schemes at boot and keeps them in memory for low-latency responses.

### Design Principles

- **Stateless**: Every request is self-contained. No session state or cookies required.
- **Paginated**: All list endpoints use `page` + `limit` pagination with metadata in the response.
- **Lazy-evaluated**: Fund metrics are pre-computed at boot for the top funds; lower-priority funds are computed on first access.
- **Live-synced**: Individual fund endpoints (`/api/fund/:schemeCode`) attempt a live NAV sync from mfapi.in on every call, returning the most up-to-date data possible.
- **Safe nulls**: All metric fields may be `null` if the fund lacks sufficient history. Never assume a metric is present.

### Server Lifecycle

The server marks itself as "ready" (`dataReady: true`) after completing the full boot sequence. During this time, `/api/status` returns `ready: false`. The frontend polls this endpoint every 2 seconds until the server is ready. Once ready, all other endpoints are available.

---

## 2. Authentication

### Public Endpoints (`/api/*`)

No authentication required. All `/api/*` endpoints are publicly accessible subject to rate limiting.

### Admin Endpoints (`/admin/*`)

Admin endpoints are protected by an optional shared secret. To enable protection, set `ADMIN_SECRET` in your `.env` file:

```env
ADMIN_SECRET=your_secret_string_here
```

All requests to `/admin/*` must include the matching header:

```http
X-Admin-Secret: your_secret_string_here
```

If `ADMIN_SECRET` is not set in the environment, admin endpoints are **open** (no auth required). This is acceptable for local/internship use; set a secret for any deployment accessible from a network.

**Unauthorized response (401):**

```json
{
  "error": "Unauthorized"
}
```

---

## 3. Rate Limiting

All `/api/*` endpoints are rate-limited at **200 requests per minute per IP address**.

Rate limit headers are included in every API response:

| Header | Description |
|---|---|
| `RateLimit-Limit` | Maximum requests per window |
| `RateLimit-Remaining` | Requests remaining in current window |
| `RateLimit-Reset` | Unix timestamp when the window resets |

**Rate limit exceeded response (429):**

```json
{
  "message": "Too many requests, please try again later."
}
```

Admin endpoints (`/admin/*`) are **not** rate-limited.

---

## 4. Error Handling

All errors return a JSON object with an `error` field.

| HTTP Status | Meaning | Example Cause |
|---|---|---|
| `400 Bad Request` | Invalid query parameters | Fewer than 2 codes in `/api/compare` |
| `401 Unauthorized` | Missing/invalid admin secret | Wrong `X-Admin-Secret` header |
| `404 Not Found` | Resource does not exist | Unknown `schemeCode` in `/api/fund/:code` |
| `429 Too Many Requests` | Rate limit exceeded | >200 requests/min from same IP |
| `500 Internal Server Error` | Upstream failure | mfapi.in unreachable during live sync |

**Error response shape:**

```json
{
  "error": "Human-readable error description"
}
```

---

## 5. Public Endpoints

---

### 5.1 GET /api/status

Returns the server's current readiness state and data loading progress. Poll this endpoint at boot to determine when the server is ready to serve fund data.

**Request:**

```http
GET /api/status HTTP/1.1
Host: localhost:3001
```

**Response (server loading):**

```json
{
  "ready": false,
  "progress": {
    "phase": "computing_metrics",
    "completed": 847,
    "total": 3000,
    "cached": 312
  },
  "fundCount": 9127
}
```

**Response (server ready):**

```json
{
  "ready": true,
  "progress": {
    "phase": "complete",
    "completed": 3000,
    "total": 3000,
    "cached": 2814
  },
  "fundCount": 9127
}
```

**Response Fields:**

| Field | Type | Description |
|---|---|---|
| `ready` | `boolean` | `true` once boot sequence is fully complete |
| `progress.phase` | `string` | Current boot phase label |
| `progress.completed` | `integer` | Funds fully processed |
| `progress.total` | `integer` | Total funds targeted for pre-computation |
| `progress.cached` | `integer` | Funds loaded from disk cache (no network call) |
| `fundCount` | `integer` | Total schemes loaded from AMFI feed |

**Boot Phase Values:**

| Phase | Description |
|---|---|
| `init` | Server starting, no data yet |
| `loading_amfi` | Fetching AMFI NAV feed |
| `fetching_navs` | Batch-fetching NAV histories |
| `computing_metrics` | Running metric calculations |
| `enriching` | Applying AUM/TER/Riskometer |
| `complete` | Boot finished, server ready |

---

### 5.2 GET /api/categories

Returns a summary of fund counts grouped by type and sub-category. Optionally filtered by plan type and option type.

**Request:**

```http
GET /api/categories HTTP/1.1
GET /api/categories?planType=Direct&optionType=Growth HTTP/1.1
```

**Query Parameters:**

| Parameter | Type | Required | Description |
|---|---|---|---|
| `planType` | `string` | No | Filter by `Direct` or `Regular` |
| `optionType` | `string` | No | Filter by `Growth` or `IDCW` |

**Response (no filters):**

```json
{
  "Equity": {
    "count": 1842,
    "subCategories": {
      "Large Cap": 142,
      "Mid Cap": 112,
      "Small Cap": 98,
      "Flexi Cap": 86,
      "ELSS": 134,
      "Multi Cap": 64,
      "Large & Mid Cap": 72,
      "Sectoral/Thematic": 610,
      "Focused Fund": 84,
      "Value Fund": 52,
      "Dividend Yield": 36,
      "Contra Fund": 22
    }
  },
  "Debt": {
    "count": 2140,
    "subCategories": {
      "Short Duration": 240,
      "Medium Duration": 160,
      ...
    }
  },
  "Hybrid": { "count": 890, "subCategories": { ... } },
  "Solution Oriented": { "count": 210, "subCategories": { ... } },
  "Other": { "count": 4045, "subCategories": { ... } }
}
```

---

### 5.3 GET /api/funds

Returns a paginated, filtered, and sorted list of mutual fund schemes with their computed metrics.

**Request:**

```http
GET /api/funds?type=Equity&planType=Direct&optionType=Growth&sortBy=sharpeRatio&order=desc&page=1&limit=20
```

**Query Parameters:**

| Parameter | Type | Default | Description |
|---|---|---|---|
| `type` | `string` | — | Fund type: `Equity`, `Debt`, `Hybrid`, `Solution Oriented`, `Other` |
| `subCategory` | `string` | — | Sub-category name or comma-separated list: `Large Cap,Mid Cap` |
| `planType` | `string` | — | `Direct` or `Regular` |
| `optionType` | `string` | — | `Growth` or `IDCW` |
| `marketCap` | `string` | — | Alias for `subCategory` — for market-cap filtering: `Large Cap,Mid Cap,Small Cap` |
| `search` | `string` | — | Full-text search across `schemeName` and `amc` (case-insensitive, partial match) |
| `sortBy` | `string` | `schemeName` | Field to sort by — see sortable fields below |
| `order` | `string` | `asc` | Sort direction: `asc` or `desc` |
| `page` | `integer` | `1` | Page number (1-indexed) |
| `limit` | `integer` | `20` | Results per page (max: 100) |

**Sortable Fields:**

`schemeName`, `cagr1y`, `cagr3y`, `cagr5y`, `cagrSinceInception`, `standardDeviation`, `sharpeRatio`, `sortinoRatio`, `calmarRatio`, `beta`, `jensensAlpha`, `informationRatio`, `rSquared`, `upsideCapture`, `downsideCapture`, `maxDrawdown`, `consistencyScore`, `aum`, `ter`, `nav`

**Response:**

```json
{
  "funds": [
    {
      "schemeCode": 120503,
      "schemeName": "Axis Bluechip Fund - Direct Plan - Growth",
      "amc": "Axis Mutual Fund",
      "type": "Equity",
      "subCategory": "Large Cap",
      "planType": "Direct",
      "optionType": "Growth",
      "nav": 62.84,
      "date": "24-Jun-2026",
      "cagr1y": 14.2,
      "cagr3y": 12.8,
      "cagr5y": 18.1,
      "cagrSinceInception": 16.4,
      "standardDeviation": 14.2,
      "sharpeRatio": 0.87,
      "sortinoRatio": 1.12,
      "calmarRatio": 0.91,
      "beta": 0.94,
      "jensensAlpha": 1.8,
      "informationRatio": 0.42,
      "rSquared": 92.4,
      "upsideCapture": 96.2,
      "downsideCapture": 88.7,
      "maxDrawdown": -24.1,
      "consistencyScore": 7.8,
      "riskLevel": "Moderately High",
      "ter": 0.52,
      "aum": 34218.6,
      "benchmarkName": "NIFTY 100 TRI"
    }
  ],
  "pagination": {
    "page": 1,
    "limit": 20,
    "totalCount": 1842,
    "totalPages": 93
  }
}
```

**Notes:**
- Fields may be `null` for funds with insufficient NAV history.
- Sorting on null values always places nulls last regardless of sort direction.
- Metrics are lazily evaluated for paginated funds not pre-computed at boot.

---

### 5.4 GET /api/fund/:schemeCode

Returns the full detail for a single fund scheme, including a live NAV sync from mfapi.in and on-the-fly metric recalculation if the cached values are stale or incomplete.

**Request:**

```http
GET /api/fund/120503 HTTP/1.1
```

**Path Parameters:**

| Parameter | Type | Required | Description |
|---|---|---|---|
| `schemeCode` | `integer` | Yes | AMFI scheme code (5–6 digits) |

**Response:**

```json
{
  "schemeCode": 120503,
  "isinGrowth": "INF846K01DP8",
  "isinIDCW": null,
  "schemeName": "Axis Bluechip Fund - Direct Plan - Growth",
  "amc": "Axis Mutual Fund",
  "type": "Equity",
  "subCategory": "Large Cap",
  "schemeCategory": "Open Ended Schemes(Equity Scheme - Large Cap Fund)",
  "planType": "Direct",
  "optionType": "Growth",
  "nav": 62.84,
  "date": "24-Jun-2026",

  "cagr1y": 14.2,
  "cagr3y": 12.8,
  "cagr5y": 18.1,
  "cagrSinceInception": 16.4,
  "cagrDataQuality": { "cagr1y": 0, "cagr3y": 0, "cagr5y": 2 },

  "rolling1yMin": 3.2,
  "rolling1yMax": 52.8,
  "rolling1yPositivePct": 86.4,
  "rolling3yP10": 8.1,
  "rolling3yP25": 10.2,
  "rolling3yMedian": 13.8,
  "rolling3yP75": 17.2,
  "rolling3yP90": 21.4,

  "standardDeviation": 14.2,
  "maxDrawdown": -24.1,
  "maxDrawdownPeakDate": "2020-01-14",
  "maxDrawdownTroughDate": "2020-03-23",
  "maxDrawdownRecoveryDate": "2020-10-08",
  "riskLevel": "Moderately High",
  "_amfiRiskometer": true,

  "sharpeRatio": 0.87,
  "sortinoRatio": 1.12,
  "calmarRatio": 0.91,

  "beta": 0.94,
  "jensensAlpha": 1.8,
  "informationRatio": 0.42,
  "rSquared": 92.4,
  "upsideCapture": 96.2,
  "downsideCapture": 88.7,

  "consistencyScore": 7.8,

  "amfiIR1yDirect": 0.31,
  "amfiIR3yDirect": 0.24,
  "amfiIR5yDirect": 0.38,
  "amfiIR10yDirect": null,
  "amfiIR1yRegular": 0.18,
  "amfiIR3yRegular": 0.14,
  "amfiIR5yRegular": 0.22,
  "amfiIR10yRegular": null,

  "ter": 0.52,
  "aum": 34218.6,
  "benchmarkName": "NIFTY 100 TRI",

  "benchmarkCagr3y": 11.2,
  "benchmarkCagr5y": 16.8
}
```

**Response Fields — Extended:**

| Field | Type | Description |
|---|---|---|
| `cagrDataQuality` | `object` | Gap days used in each CAGR lookback (0 = exact date match) |
| `rolling1yMin/Max` | `number\|null` | Min/max 1Y rolling return across all daily-step windows |
| `rolling1yPositivePct` | `number\|null` | % of 1Y rolling windows with positive return |
| `rolling3yP10` – `rolling3yP90` | `number\|null` | Percentile distribution of 3Y monthly-step rolling returns |
| `maxDrawdownPeakDate` | `string\|null` | ISO date of NAV peak before max drawdown |
| `maxDrawdownTroughDate` | `string\|null` | ISO date of NAV trough |
| `maxDrawdownRecoveryDate` | `string\|null` | ISO date NAV recovered; `null` if not yet recovered |
| `_amfiRiskometer` | `boolean` | `true` if riskLevel is from AMFI; `false` = computed percentile |
| `amfiIR*` | `number\|null` | AMFI-published Information Ratios (not platform-computed) |
| `benchmarkCagr3y/5y` | `number\|null` | Benchmark TRI CAGR for reference comparison |

**404 — Fund Not Found:**

```json
{
  "error": "Fund not found"
}
```

---

### 5.5 GET /api/fund/:schemeCode/nav-history

Returns a sampled time series of monthly NAV data for charting. At most 200 data points are returned for any period, sampled evenly from the full history.

**Request:**

```http
GET /api/fund/120503/nav-history?period=5y HTTP/1.1
```

**Path Parameters:**

| Parameter | Type | Required | Description |
|---|---|---|---|
| `schemeCode` | `integer` | Yes | AMFI scheme code |

**Query Parameters:**

| Parameter | Type | Default | Description |
|---|---|---|---|
| `period` | `string` | `5y` | History period: `1y`, `3y`, `5y`, `max` |

**Period Definitions:**

| Value | Lookback |
|---|---|
| `1y` | 1 year from today |
| `3y` | 3 years from today |
| `5y` | 5 years from today |
| `max` | Full available history (up to 100 years) |

**Response:**

```json
{
  "data": [
    { "date": "2021-06-24", "nav": 38.92 },
    { "date": "2021-07-28", "nav": 39.44 },
    { "date": "2021-08-31", "nav": 41.12 },
    { "date": "2021-09-30", "nav": 42.88 },
    ...
    { "date": "2026-06-24", "nav": 62.84 }
  ],
  "meta": {
    "fund_house": "Axis Mutual Fund",
    "scheme_name": "Axis Bluechip Fund",
    "scheme_category": "Open Ended Schemes",
    "scheme_type": "Open Ended"
  }
}
```

**Response Fields:**

| Field | Type | Description |
|---|---|---|
| `data` | `array` | Array of `{date, nav}` objects in chronological order |
| `data[].date` | `string` | ISO 8601 date (`YYYY-MM-DD`) |
| `data[].nav` | `number` | NAV in INR, > 0 |
| `meta` | `object` | Fund metadata from mfapi.in |

**Empty History:**

```json
{
  "data": [],
  "meta": {}
}
```

---

### 5.6 GET /api/compare

Returns side-by-side full fund details for 2–4 funds, with live NAV sync and on-the-fly metric calculation. Includes an optional warning if funds span different types or sub-categories.

**Request:**

```http
GET /api/compare?codes=120503,119551,118989 HTTP/1.1
```

**Query Parameters:**

| Parameter | Type | Required | Description |
|---|---|---|---|
| `codes` | `string` | Yes | Comma-separated list of 2–4 AMFI scheme codes |

**Response:**

```json
{
  "funds": [
    { ...full fund object (same schema as /api/fund/:code)... },
    { ...full fund object... },
    { ...full fund object... }
  ],
  "warning": "Comparing funds across sub-categories (Large Cap, Mid Cap). Consider comparing within the same category for best results."
}
```

**Warning Conditions:**

| Condition | Warning Message |
|---|---|
| Funds span different `type` values | "Comparing funds across different categories (Equity, Debt)..." |
| Funds span different `subCategory` values | "Comparing funds across sub-categories (Large Cap, Mid Cap)..." |
| All funds in same type + sub-category | `null` (no warning) |

**400 — Invalid codes count:**

```json
{
  "error": "Provide 2-4 scheme codes separated by commas"
}
```

**404 — Too few valid funds found:**

```json
{
  "error": "Not enough valid funds found"
}
```

---

### 5.7 GET /api/search

Full-text search across scheme name and AMC name. Returns the top 20 matching funds as lightweight objects (no metrics — use `/api/fund/:code` for full detail).

**Request:**

```http
GET /api/search?q=axis+blue HTTP/1.1
```

**Query Parameters:**

| Parameter | Type | Required | Description |
|---|---|---|---|
| `q` | `string` | Yes | Search query (minimum 2 characters, case-insensitive, partial match) |

**Response:**

```json
{
  "results": [
    {
      "schemeCode": 120503,
      "schemeName": "Axis Bluechip Fund - Direct Plan - Growth",
      "type": "Equity",
      "subCategory": "Large Cap",
      "planType": "Direct",
      "optionType": "Growth",
      "nav": 62.84
    },
    {
      "schemeCode": 120504,
      "schemeName": "Axis Bluechip Fund - Regular Plan - Growth",
      "type": "Equity",
      "subCategory": "Large Cap",
      "planType": "Regular",
      "optionType": "Growth",
      "nav": 58.12
    }
  ]
}
```

**Empty Result (query too short):**

```json
{
  "results": []
}
```

**Notes:**
- Minimum query length is 2 characters. Shorter queries return `{ "results": [] }` without error.
- Search is performed against the in-memory fund list — no database query, sub-millisecond on warm server.
- Results are limited to 20 items. No pagination for search results.
- Search matches `schemeName` OR `amc` (AMC name).

---

## 6. Admin Endpoints

Admin endpoints require the `X-Admin-Secret` header when `ADMIN_SECRET` is configured in `.env`.

---

### 6.1 GET /admin/sync-ter

Triggers a full refresh of AMFI Total Expense Ratio data from the AMFI TER XLSX file. Replaces the current `data/ter-data.json`.

**Request:**

```http
GET /admin/sync-ter HTTP/1.1
X-Admin-Secret: your_secret_here
```

**Response (success):**

```json
{
  "ok": true,
  "schemesProcessed": 9112,
  "date": "2026-06-24",
  "message": "TER sync complete — 9112 schemes processed"
}
```

**Response (failure):**

```json
{
  "ok": false,
  "error": "Failed to fetch TER XLSX: connect ETIMEDOUT"
}
```

**Notes:**
- This is the same operation as the `09:00 IST` daily cron job.
- Takes approximately 30–60 seconds depending on AMFI server response time.
- The in-memory fund list is updated with fresh TER values after sync.

---

### 6.2 GET /admin/sync-aum

Triggers a fresh AUM, Riskometer, and Information Ratio sync from the AMFI Fund Performance API. Re-applies updated values to all in-memory funds.

**Request:**

```http
GET /admin/sync-aum HTTP/1.1
X-Admin-Secret: your_secret_here
```

**Response (success):**

```json
{
  "ok": true,
  "schemesProcessed": 3847,
  "riskometerUpdated": 3621,
  "message": "AUM + Riskometer sync complete — 3847 schemes updated, 3621 riskometers refreshed"
}
```

**Response (failure):**

```json
{
  "ok": false,
  "error": "AMFI API returned 503"
}
```

**Notes:**
- This is the same operation as the `09:30 IST` daily cron job.
- The AMFI Fund Performance API covers open-ended schemes only (~3,800–4,000 schemes).
- Matching between AMFI NAV scheme codes and Fund Performance API names uses fuzzy normalisation (~95% match rate).

---

### 6.3 GET /admin/sync-tri

Triggers a full refresh of all benchmark TRI (Total Return Index) time series from NSE/BSE. Rebuilds the `fundBenchmarkTRIs` lookup map in memory.

**Request:**

```http
GET /admin/sync-tri HTTP/1.1
X-Admin-Secret: your_secret_here
```

**Response (success):**

```json
{
  "ok": true,
  "benchmarksSynced": 48,
  "message": "TRI sync complete — 48 benchmark indices refreshed"
}
```

**Response (failure):**

```json
{
  "ok": false,
  "error": "NSE API rate limit exceeded"
}
```

**Notes:**
- This is the same operation as the `09:31 IST` daily cron job.
- After TRI sync, all funds flagged with `_needsTRIRecompute` will have Beta, Alpha, IR, and Capture Ratios recalculated on next individual fund access.
- `data/tri-data.json` is updated on disk after sync.

---

## 7. Fund Object Schema

Complete schema for a fund object returned by `/api/fund/:schemeCode` and `/api/compare`.

```typescript
interface Fund {
  // ── Identity ─────────────────────────────────────────────────────────────
  schemeCode:       number;          // AMFI scheme code (5–6 digits)
  isinGrowth:       string | null;   // ISIN for Growth option
  isinIDCW:         string | null;   // ISIN for IDCW (Dividend) option
  schemeName:       string;          // Full AMFI scheme name
  amc:              string;          // Asset Management Company name
  type:             FundType;        // Top-level category
  subCategory:      string | null;   // SEBI sub-category
  schemeCategory:   string | null;   // AMFI full category string
  planType:         PlanType;        // Direct | Regular
  optionType:       OptionType;      // Growth | IDCW

  // ── NAV ──────────────────────────────────────────────────────────────────
  nav:              number;          // Latest NAV (INR)
  date:             string;          // NAV date (DD-Mon-YYYY)

  // ── Returns ──────────────────────────────────────────────────────────────
  cagr1y:           number | null;   // 1-year CAGR (%)
  cagr3y:           number | null;   // 3-year CAGR (%)
  cagr5y:           number | null;   // 5-year CAGR (%)
  cagrSinceInception: number | null; // CAGR since launch (%)
  cagrDataQuality:  object | null;   // {cagr1y: gapDays, ...}

  // ── Rolling Returns ───────────────────────────────────────────────────────
  rolling1yMin:         number | null;
  rolling1yMax:         number | null;
  rolling1yPositivePct: number | null; // % of windows with positive return
  rolling3yP10:         number | null;
  rolling3yP25:         number | null;
  rolling3yMedian:      number | null;
  rolling3yP75:         number | null;
  rolling3yP90:         number | null;

  // ── Risk ─────────────────────────────────────────────────────────────────
  standardDeviation:         number | null;   // Annualised (%)
  maxDrawdown:               number | null;   // Negative value (%)
  maxDrawdownPeakDate:       string | null;   // ISO date
  maxDrawdownTroughDate:     string | null;   // ISO date
  maxDrawdownRecoveryDate:   string | null;   // ISO date | null if not recovered
  riskLevel:                 RiskLevel | null;
  _amfiRiskometer:           boolean;         // true = AMFI-sourced

  // ── Risk-Adjusted ─────────────────────────────────────────────────────────
  sharpeRatio:      number | null;
  sortinoRatio:     number | null;
  calmarRatio:      number | null;

  // ── Benchmark-Relative ───────────────────────────────────────────────────
  beta:             number | null;
  jensensAlpha:     number | null;   // (%)
  informationRatio: number | null;
  rSquared:         number | null;   // 0–100 scale
  upsideCapture:    number | null;   // (%)
  downsideCapture:  number | null;   // (%)

  // ── Peer Scoring ─────────────────────────────────────────────────────────
  consistencyScore: number | null;   // 0–10

  // ── AMFI-Published IRs ───────────────────────────────────────────────────
  amfiIR1yDirect:   number | null;
  amfiIR3yDirect:   number | null;
  amfiIR5yDirect:   number | null;
  amfiIR10yDirect:  number | null;
  amfiIR1yRegular:  number | null;
  amfiIR3yRegular:  number | null;
  amfiIR5yRegular:  number | null;
  amfiIR10yRegular: number | null;

  // ── Cost & AUM ───────────────────────────────────────────────────────────
  ter:              number | null;   // Total Expense Ratio (% p.a.)
  aum:              number | null;   // AUM in Crores (₹ Cr)
  benchmarkName:    string | null;   // AMFI-declared benchmark name
}
```

---

## 8. Metrics Reference

| Metric | Field | Unit | Methodology Summary |
|---|---|---|---|
| CAGR 1Y | `cagr1y` | % | `(End NAV / Start NAV)^(1/1) - 1`; closest prior NAV, max 7-day gap |
| CAGR 3Y | `cagr3y` | % | Same; 3-year lookback |
| CAGR 5Y | `cagr5y` | % | Same; 5-year lookback |
| CAGR Since Inception | `cagrSinceInception` | % | From first available NAV |
| Rolling 1Y Min/Max | `rolling1yMin/Max` | % | Daily-step 1Y windows over full history |
| Rolling 3Y Percentiles | `rolling3yP10`–`P90` | % | Monthly-step 3Y windows; p10/p25/median/p75/p90 |
| Standard Deviation | `standardDeviation` | % (annual) | `σ_monthly × √12`; sample StdDev; 36-month lookback |
| Max Drawdown | `maxDrawdown` | % (negative) | Two-pass O(n) scan; peak → trough |
| Drawdown Recovery | `maxDrawdownRecoveryDate` | date | First date NAV ≥ pre-drawdown peak |
| Sharpe Ratio | `sharpeRatio` | ratio | `(R_fund − R_f) / σ_fund`; geometric monthly RFR from RBI T-bill |
| Sortino Ratio | `sortinoRatio` | ratio | `(R_fund − R_f) / σ_downside`; downside = returns < 0 |
| Calmar Ratio | `calmarRatio` | ratio | `3Y CAGR% / \|Max Drawdown%\|` |
| Beta | `beta` | ratio | `Cov(fund, TRI) / Var(TRI)`; 36 aligned monthly returns; TER-corrected |
| Jensen's Alpha | `jensensAlpha` | % | `R_fund − [R_f + β × (R_bench − R_f)]`; geometric annualisation |
| Information Ratio | `informationRatio` | ratio | `(R_fund − R_bench) / Tracking Error`; ≥36 aligned months |
| R² | `rSquared` | 0–100 | Pearson R² between fund and benchmark monthly returns |
| Upside Capture | `upsideCapture` | % | `R_fund_up / R_bench_up`; Morningstar method; ≥10 up-months |
| Downside Capture | `downsideCapture` | % | `R_fund_down / R_bench_down`; ≥6 down-months |
| Consistency Score | `consistencyScore` | 0–10 | Composite: 30% rolling median · 20% positive% · 20% downside capture · 20% Sortino · 10% CAGR |

---

## 9. Enumerated Values

### Fund Type (`type`)

| Value | Description |
|---|---|
| `Equity` | Equity-oriented schemes |
| `Debt` | Debt/fixed income schemes |
| `Hybrid` | Hybrid schemes (equity + debt mix) |
| `Solution Oriented` | Retirement/children's funds |
| `Other` | Index funds, ETFs, Fund of Funds |

### Plan Type (`planType`)

| Value | Description |
|---|---|
| `Direct` | Direct plan — no distributor commission |
| `Regular` | Regular plan — includes distributor commission |

### Option Type (`optionType`)

| Value | Description |
|---|---|
| `Growth` | Returns reinvested in NAV |
| `IDCW` | Income Distribution cum Capital Withdrawal (formerly "Dividend") |

### Risk Level (`riskLevel`) — SEBI Riskometer Labels

| Value | Risk Colour |
|---|---|
| `Low` | 🟢 |
| `Low to Moderate` | 🟡 |
| `Moderate` | 🟡 |
| `Moderately High` | 🟠 |
| `High` | 🔴 |
| `Very High` | 🔴 |

---

## 10. Usage Examples

### JavaScript (fetch)

```javascript
// Get top 10 Equity Direct Growth funds by 5Y CAGR
const response = await fetch(
  'http://localhost:3001/api/funds?type=Equity&planType=Direct&optionType=Growth&sortBy=cagr5y&order=desc&limit=10'
);
const { funds, pagination } = await response.json();

// Get full fund detail
const fundRes = await fetch('http://localhost:3001/api/fund/120503');
const fund = await fundRes.json();
console.log(`${fund.schemeName}: Sharpe = ${fund.sharpeRatio}`);

// Get NAV history for charting
const navRes = await fetch('http://localhost:3001/api/fund/120503/nav-history?period=5y');
const { data } = await navRes.json();
// data: [{date: "2021-06-24", nav: 38.92}, ...]

// Compare 3 funds
const cmpRes = await fetch('http://localhost:3001/api/compare?codes=120503,119551,118989');
const { funds: compared, warning } = await cmpRes.json();
```

### Python (requests)

```python
import requests

BASE_URL = "http://localhost:3001"

# Wait for server ready
import time
while True:
    r = requests.get(f"{BASE_URL}/api/status")
    if r.json()["ready"]:
        break
    print(f"Loading... {r.json()['progress']['phase']}")
    time.sleep(2)

# Get all Large Cap Direct Growth funds
r = requests.get(f"{BASE_URL}/api/funds", params={
    "type": "Equity",
    "subCategory": "Large Cap",
    "planType": "Direct",
    "optionType": "Growth",
    "sortBy": "consistencyScore",
    "order": "desc",
    "limit": 50
})
funds = r.json()["funds"]

# Extract metrics into a DataFrame
import pandas as pd
df = pd.DataFrame([{
    "name": f["schemeName"],
    "cagr_3y": f["cagr3y"],
    "sharpe": f["sharpeRatio"],
    "beta": f["beta"],
    "max_dd": f["maxDrawdown"],
    "aum": f["aum"]
} for f in funds])

print(df.sort_values("sharpe", ascending=False).head(10))
```

### cURL

```bash
# Check server status
curl http://localhost:3001/api/status

# Search for a fund
curl "http://localhost:3001/api/search?q=parag+parikh"

# Get fund detail
curl http://localhost:3001/api/fund/122639

# Get 5Y NAV history
curl "http://localhost:3001/api/fund/122639/nav-history?period=5y"

# Compare two funds
curl "http://localhost:3001/api/compare?codes=122639,120503"

# Admin: Manual AUM sync
curl -H "X-Admin-Secret: your_secret" http://localhost:3001/admin/sync-aum
```

---

*Document prepared by Kaushik Jadhav — Data Analyst Intern*
*Financial Intelligence Platform v2.0.0 — June 2026*
