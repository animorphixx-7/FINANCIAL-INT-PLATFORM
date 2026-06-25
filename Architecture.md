# Architecture Documentation

## Financial Intelligence Platform
### Mutual Fund Analytics & Performance Evaluation System

---

## 1. System Overview

The Financial Intelligence Platform follows a **layered monolithic architecture** with clear separation between HTTP handling, business logic, data persistence, and the frontend SPA. The platform is intentionally kept as a single deployable Node.js process to minimise operational complexity for an internship-stage project, while the code structure supports straightforward extraction into microservices if required.

---

## 2. High-Level Architecture Diagram

```mermaid
graph TD
    subgraph CLIENT["🌐 Client Layer"]
        B1["Browser SPA\nHTML5 + ES Modules\nTailwind CSS + Chart.js"]
        B2["Home View\n(Fund Explorer)"]
        B3["Fund Detail View\n(Metrics + Chart)"]
        B4["Compare View\n(2–4 Funds)"]
        B5["Search View"]
    end

    subgraph API["⚡ API Layer (Express.js)"]
        A1["routes/api.js\nGET /api/*\n7 public endpoints"]
        A2["routes/admin.js\nGET /admin/*\n3 sync endpoints"]
        A3["routes/ter.js\nTER routes"]
        MW["Middleware Stack\nHelmet · Rate Limit\nCORS · SPA Fallback"]
    end

    subgraph BL["🧠 Business Logic Layer"]
        S1["metricsCalculator.js\nCAGR · StdDev · Sharpe\nSortino · Beta · Alpha\nDrawdown · Capture"]
        S2["amfiParser.js\nNAV Feed Parser\nScheme Classifier"]
        S3["dataFetcher.js\nNAV History\nPer-scheme Cache"]
        S4["fundPerformanceService.js\nAUM · Benchmark\nRiskometer · IR"]
        S5["triService.js\nNSE/BSE TRI\nBenchmark History"]
        S6["terService.js\nTER XLSX\nIngestion"]
        S7["riskFreeRate.js\nRBI T-Bill Rate"]
    end

    subgraph CACHE["💾 Caching Layer (3-Tier)"]
        C1["Tier 1: In-Memory\nappState.js\nO(1) lookup"]
        C2["Tier 2: Disk Cache\nPer-scheme JSON\n24h TTL"]
        C3["Tier 3: Snapshot\nProcessed data\nFull persistence"]
    end

    subgraph DATA["📂 Data Layer"]
        D1["aum-data.json\nDaily AUM"]
        D2["benchmark-data.json\nFund→Benchmark Map"]
        D3["ir-data.json\nAMFI IRs"]
        D4["riskometer-data.json\nSEBI Labels"]
        D5["ter-data.json\nExpense Ratios"]
        D6["tri-data.json\nBenchmark TRI (~14MB)"]
    end

    subgraph EXT["🌍 External Data Sources"]
        E1["amfiindia.com\nLive NAV Feed\n~9100 schemes"]
        E2["mfapi.in\nNAV History API\n24h TTL"]
        E3["AMFI Fund Perf API\nAUM · IR · Riskometer\nDaily cron 09:30 IST"]
        E4["NSE/BSE Indices\nTRI Benchmarks\nDaily cron 09:31 IST"]
        E5["AMFI TER XLSX\nExpense Ratios\nDaily cron 09:00 IST"]
        E6["CCIL India\nRBI 91-day T-Bill\n24h cache"]
    end

    B1 --> MW
    B2 & B3 & B4 & B5 --> B1
    MW --> A1 & A2 & A3
    A1 & A2 & A3 --> S1 & S2 & S3 & S4 & S5 & S6 & S7
    S1 & S2 & S3 & S4 & S5 & S6 & S7 --> C1
    C1 --> C2 --> C3
    C3 --> D1 & D2 & D3 & D4 & D5 & D6
    S3 --> E2
    S2 --> E1
    S4 --> E3
    S5 --> E4
    S6 --> E5
    S7 --> E6
```

---

## 3. Boot Sequence Flow

```mermaid
sequenceDiagram
    participant SRV as server.js
    participant BOOT as boot/startup.js
    participant RFR as riskFreeRate.js
    participant TER as terService.js
    participant FPS as fundPerformanceService.js
    participant TRI as triService.js
    participant AMFI as amfiParser.js
    participant FETCH as dataFetcher.js
    participant CALC as metricsCalculator.js
    participant STATE as shared/appState.js

    SRV->>BOOT: boot()
    Note over BOOT: Phase 1 — Init Data Services

    BOOT->>RFR: initRiskFreeRate()
    RFR-->>BOOT: risk-free rate (% p.a.)

    BOOT->>TER: initTER()
    TER-->>BOOT: TER index loaded

    BOOT->>FPS: initFundPerformance()
    FPS-->>BOOT: AUM / Benchmark / IR / Riskometer loaded

    BOOT->>TRI: initTRI()
    TRI-->>BOOT: TRI history loaded from disk

    Note over BOOT: Phase 2 — Parse Live AMFI Feed

    BOOT->>AMFI: parseAMFINav()
    AMFI-->>BOOT: allFunds[] (~9100 schemes)
    BOOT->>AMFI: selectTopFunds(allFunds)
    AMFI-->>BOOT: prioritised subset

    Note over BOOT: Phase 3 — Batch Fetch NAV Histories

    BOOT->>FETCH: batchFetchNavs(prioritisedFunds)
    FETCH-->>BOOT: Map<schemeCode, navData> (disk cache + network)

    Note over BOOT: Phase 4 — Compute Metrics

    loop For each fund
        BOOT->>CALC: calculateAllMetrics(navData, type, tri)
        CALC-->>BOOT: {cagr, stdDev, sharpe, beta, ...}
    end

    Note over BOOT: Phase 5 — Enrich with AMFI Data

    BOOT->>STATE: applyTER(funds)
    BOOT->>STATE: applyAUMandBenchmark(funds)
    BOOT->>STATE: applyIR(funds)
    BOOT->>STATE: applyRiskometer(funds)

    Note over BOOT: Phase 6 — Peer Normalisation

    BOOT->>CALC: recomputeRiskLevels(funds)
    BOOT->>CALC: recomputeConsistencyScores(funds)

    Note over BOOT: Phase 7 — Mark Ready

    BOOT->>STATE: state.dataReady = true
    STATE-->>SRV: Server now serving requests
```

---

## 4. Request Lifecycle

```mermaid
sequenceDiagram
    participant UI as Browser SPA
    participant MW as Express Middleware
    participant RT as routes/api.js
    participant ST as shared/appState.js
    participant SVC as services/
    participant EXT as External API

    UI->>MW: GET /api/fund/120503
    MW->>MW: Helmet headers
    MW->>MW: Rate limit check (200/min/IP)
    MW->>RT: Route match → /fund/:schemeCode

    RT->>ST: state.fundsByCode["120503"]
    ST-->>RT: fund object (in-memory)

    RT->>SVC: fetchSchemeNav("120503")

    alt Disk cache hit (< 24h)
        SVC-->>RT: navData from disk
    else Cache miss
        SVC->>EXT: GET mfapi.in/mf/120503
        EXT-->>SVC: full NAV history
        SVC->>SVC: Save to disk cache
        SVC-->>RT: navData
    end

    RT->>SVC: calculateAllMetrics(navData, ...)
    SVC-->>RT: {cagr1y, sharpe, beta, ...}
    RT->>ST: Object.assign(fund, metrics)
    RT-->>UI: JSON response (fund + metrics)
```

---

## 5. Three-Tier Caching Architecture

```mermaid
graph LR
    REQ["Incoming Request\nfund/:schemeCode"] --> T1

    subgraph T1["Tier 1 — In-Memory"]
        IM["appState.fundsByCode{}\nO(1) lookup\nLost on restart"]
    end

    subgraph T2["Tier 2 — Disk Cache"]
        DC["cache/<schemeCode>.json\nNAV history\n24h TTL"]
    end

    subgraph T3["Tier 3 — Processed Snapshot"]
        PS["data/processed.json\nFull enriched fund list\nMetrics included"]
    end

    subgraph NET["Network Tier"]
        API["mfapi.in\nExternal API"]
    end

    T1 -- "HIT → Return immediately" --> RESP["JSON Response"]
    T1 -- "MISS" --> T2
    T2 -- "HIT → Load, skip network" --> T1
    T2 -- "MISS" --> T3
    T3 -- "HIT → Restore full state" --> T1
    T3 -- "MISS" --> NET
    NET -- "Fetch + compute + save all 3 tiers" --> T1

    style T1 fill:#22c55e,color:#fff
    style T2 fill:#3b82f6,color:#fff
    style T3 fill:#a855f7,color:#fff
    style NET fill:#ef4444,color:#fff
```

**Cache performance characteristics:**

| Tier | Access Time | Persistence | Population |
|---|---|---|---|
| In-memory | ~0ms | Lost on restart | Boot sequence |
| Disk cache | 1–5ms | 24h TTL per scheme | First fetch |
| Processed snapshot | 50–200ms | Permanent | Full boot completion |
| Network (cold) | 200–2000ms | N/A | Cache miss only |

---

## 6. Data Pipeline Architecture

```mermaid
graph TD
    subgraph SOURCES["External Sources"]
        S1["amfiindia.com\nNAV text feed"]
        S2["mfapi.in\nNAV history JSON"]
        S3["AMFI Fund Perf API\nAUM/IR/Riskometer"]
        S4["NSE/BSE API\nTRI indices"]
        S5["AMFI TER XLSX\nExpense ratios"]
        S6["CCIL / RBI\n91-day T-bill"]
    end

    subgraph INGEST["Ingestion Layer"]
        I1["amfiParser.js\nParse + classify\n~9100 schemes"]
        I2["dataFetcher.js\nBatch fetch + cache\nParallel: 10 concur"]
        I3["fundPerformanceService.js\nPOST + normalize\nFuzzy name match"]
        I4["triService.js\nFetch + persist\n~50 benchmarks"]
        I5["terService.js\nXLSX parse\nMulti-sheet"]
        I6["riskFreeRate.js\nHTTP + parse\n24h cache"]
    end

    subgraph COMPUTE["Computation Layer"]
        C1["metricsCalculator.js\n~1200 lines\nPure functions\nNo side effects"]
        C2["CAGR Engine\nBinary search + gap tolerance"]
        C3["Risk Engine\nStdDev · Drawdown · Riskometer"]
        C4["Risk-Adjusted Engine\nSharpe · Sortino · Calmar"]
        C5["Benchmark Engine\nBeta · Alpha · IR · Capture"]
        C6["Peer Scoring Engine\nConsistency Score 0-10"]
    end

    subgraph STORE["Storage Layer"]
        ST1["In-Memory State\nappState.js"]
        ST2["JSON Data Files\ndata/*.json"]
        ST3["Per-Scheme Cache\ncache/*.json"]
    end

    S1 --> I1 --> ST1
    S2 --> I2 --> ST3
    S3 --> I3 --> ST2
    S4 --> I4 --> ST2
    S5 --> I5 --> ST2
    S6 --> I6 --> ST2

    ST1 --> C1
    C1 --> C2 & C3 & C4 & C5 & C6
    C2 & C3 & C4 & C5 & C6 --> ST1
```

---

## 7. Frontend SPA Architecture

```mermaid
graph TD
    HTML["public/index.html\nShell + CDN imports\nTailwind · Chart.js · Material Symbols"]

    subgraph INIT["Initialisation"]
        INIT1["init.js\nBoot polling loop\nPoll /api/status until ready"]
        INIT2["router.js\nHash-based routing\n#home · #fund · #compare"]
        INIT3["state.js\nReactive frontend state\nSingle source of truth"]
    end

    subgraph VIEWS["Views"]
        V1["views/home.js\nPaginated fund list\nFilters + sort + search"]
        V2["views/fund-detail.js\nFull metrics card\nNAV chart + rolling returns"]
        V3["views/compare.js\nSide-by-side 2-4 funds\nMetric comparison table"]
        V4["views/explore.js\nFilter by type/category\nMarket cap selector"]
    end

    subgraph SHARED["Shared Modules"]
        SH1["api.js\nFetch wrapper\nAll /api/* calls"]
        SH2["charts.js\nChart.js wrappers\nNAV line + rolling dist"]
        SH3["formatters.js\nNumber · % · Date\nSafe null handling"]
        SH4["ui.js\nDOM utilities\nLoading states"]
        SH5["constants.js\nEnums · Labels\nSub-category map"]
    end

    HTML --> INIT1 --> INIT2 --> INIT3
    INIT2 --> V1 & V2 & V3 & V4
    V1 & V2 & V3 & V4 --> SH1 & SH2 & SH3 & SH4 & SH5
    SH1 --> |HTTP GET| API_SERVER["Express API\n:3001/api/*"]
```

---

## 8. Scheduled Jobs (Cron Architecture)

```mermaid
gantt
    title Daily Data Refresh Schedule (IST)
    dateFormat HH:mm
    axisFormat %H:%M

    section TER Sync
    AMFI TER XLSX fetch + parse     :09:00, 10m

    section AUM Sync
    AMFI Fund Perf API (AUM + IR + Riskometer) :09:30, 15m

    section TRI Sync
    NSE/BSE TRI indices (~50 benchmarks) :09:31, 20m
```

| Cron Job | Schedule | Function | Source |
|---|---|---|---|
| TER refresh | 09:00 IST daily | `scheduleTERCron()` | AMFI TER XLSX |
| AUM/IR/Riskometer refresh | 09:30 IST daily | `scheduleAUMCron()` | AMFI Fund Perf API |
| TRI benchmark refresh | 09:31 IST daily | `scheduleTRICron()` | NSE/BSE API |

All cron jobs are implemented via `node-cron` and can be manually triggered via the admin endpoints (`/admin/sync-ter`, `/admin/sync-aum`, `/admin/sync-tri`) with the `X-Admin-Secret` header.

---

## 9. Security Architecture

```mermaid
graph LR
    CLIENT["Client Request"] --> HELMET["Helmet.js\nSecurity Headers\nX-Frame-Options\nX-Content-Type\nHSTS"]
    HELMET --> RATE["Rate Limiter\n200 req/min/IP\nStandard headers"]
    RATE --> CORS["CORS Middleware\nSame-origin by default\nCORS_ORIGIN env opt"]
    CORS --> AUTH{"Admin\nRoute?"}
    AUTH -- "Yes (/admin/*)" --> ADMIN_AUTH["Admin Auth\nX-Admin-Secret header\nConfigurable via .env"]
    AUTH -- "No (/api/*)" --> ROUTE["Route Handler"]
    ADMIN_AUTH --> ROUTE
    ROUTE --> RESP["JSON Response"]
```

**Security controls implemented:**

| Control | Implementation | Default |
|---|---|---|
| HTTP Security Headers | `helmet()` — XFO, XCTO, HSTS, etc. | Enabled (CSP disabled for CDN) |
| Rate Limiting | `express-rate-limit`: 200 req/min/IP | Enabled on all `/api/*` routes |
| CORS | Same-origin by default | Disabled (opt-in via `CORS_ORIGIN` env) |
| Admin Auth | `X-Admin-Secret` header match | Enabled when `ADMIN_SECRET` set in `.env` |
| Input Validation | Query param parsing + type coercion | All route handlers |

---

## 10. Deployment Architecture

```mermaid
graph TD
    subgraph HOST["Host Server (Single Node.js Process)"]
        NODE["Node.js v20\nserver.js\nPort: 3001 (default)"]

        subgraph FS["File System"]
            PUBLIC["public/\nStatic SPA assets"]
            DATA["data/\nJSON data stores"]
            CACHE["cache/\nPer-scheme NAV cache"]
        end
    end

    subgraph ENV[".env Configuration"]
        E1["PORT=3001"]
        E2["ADMIN_SECRET=***"]
        E3["CORS_ORIGIN="]
        E4["LOG_LEVEL=info"]
    end

    INTERNET["Internet\nExternal APIs"] --> NODE
    BROWSER["User Browser\nSPA"] --> NODE
    NODE --> PUBLIC & DATA & CACHE
    ENV --> NODE

    subgraph FUTURE["Future: PostgreSQL Migration"]
        PG["PostgreSQL 14+\nsql/schema.sql\nsql/queries.sql"]
    end

    DATA -.-> |"Migrate via ETL"| PG
```

---

## 11. Future Microservices Split

The current monolithic design cleanly maps to potential microservices if the project scales:

```mermaid
graph LR
    subgraph CURRENT["Current: Monolith"]
        M["Node.js\nAll services\nSingle process"]
    end

    subgraph FUTURE["Future: Microservices"]
        SVC_DATA["Data Ingestion Service\namfiParser + dataFetcher\n+ fundPerformanceService"]
        SVC_METRICS["Metrics Engine Service\nmetricsCalculator\n+ triService"]
        SVC_API["API Gateway\nroutes/api\nRate limit + Auth"]
        SVC_SCHED["Scheduler Service\nCron jobs\n+ Admin sync"]
        DB["PostgreSQL\nshared store"]
        CACHE_SVC["Redis Cache\nTier 1+2 replacement"]
    end

    CURRENT -.-> |"Extract"| SVC_DATA & SVC_METRICS & SVC_API & SVC_SCHED
    SVC_DATA & SVC_METRICS --> DB
    SVC_API --> CACHE_SVC --> DB
    SVC_SCHED --> SVC_DATA
```

---

*Document prepared by Kaushik Jadhav — Data Analyst Intern*
*Financial Intelligence Platform v2.0.0 — June 2026*
