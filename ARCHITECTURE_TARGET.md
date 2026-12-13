# Aumora — Target Architecture (Services)

> **Status:** Target-state design for the [[VISION.md]] AI-wealth-manager build-out. Companion to
> `ARCHITECTURE.md` (current state) and `VISION.md` (product direction).
> **Scope:** Personal tool / capabilities sandbox today; designed so the same boundaries hold if it ever
> goes commercial.
> **Last meaningful update:** 2026-06.

---

## 0. Design Principles

1. **Cut along the polyglot seam, not arbitrary domains.** Rails stays the system of record + CRUD + the
   look-through exposure engine (SQL-bound, already excellent). Python owns the new quant + AI work
   (pandas/numpy/statsmodels, academic data, Anthropic SDK). This language boundary is the primary reason to
   split — everything else is secondary.
2. **The engine computes; the AI narrates.** (From VISION §6.1.) Numbers are produced by deterministic
   services and only *explained* by the AI service. This is enforced by the service topology: the AI service
   has no math of its own — it calls the Analytics/Exposure services as tools.
3. **Keep the relational spine cohesive.** `portfolios → portfolio_entries → etfs → etf_holdings → assets`
   stays in one database owned by Core, because the exposure engine depends on multi-table joins. New
   services own *new* data or are stateless. (See §4 — this is the most important data decision.)
4. **Source-agnostic adapters at every external boundary.** Market data, enrichment, and the LLM are all
   behind interfaces (VISION §6.4) so academic-snapshot → FMP/EODHD swaps are config changes. **The LLM
   boundary is model- AND provider-agnostic (hard requirement):** the AI layer must switch model *and*
   provider (Anthropic/OpenAI/Google/local/…) via config/env only, never touching caller code. Conversation
   and tool-orchestration logic target a neutral `LLMProvider` interface; per-provider adapters translate the
   SDK and normalize provider-specific features (prompt caching, tool-schema shape, structured outputs,
   thinking). Switching implemented providers = env change; adding a new provider = one new adapter.
5. **Pragmatic granularity.** Don't over-fragment a single-owner tool. Each service below is tagged
   **[split now]** or **[start merged]** — several can begin life inside one Python service and be peeled
   out later without changing the contracts.

---

## 1. Target Topology

```
                         ┌──────────────────────────────┐
                         │      Web Frontend (SPA)        │  React 18 + TS (unchanged)
                         │      Recharts · TanStack       │
                         └───────────────┬────────────────┘
                                         │ HTTPS / REST
                                         ▼
                         ┌──────────────────────────────┐
                         │      API Gateway / BFF         │  auth verification, routing,
                         │                                │  response shaping  [start merged → Core]
                         └───────────────┬────────────────┘
            ┌────────────────────────────┼───────────────────────────────┐
            ▼                            ▼                                ▼
┌────────────────────┐      ┌──────────────────────────┐     ┌──────────────────────────┐
│  CORE / PORTFOLIO   │      │   AI INTELLIGENCE         │     │   ANALYTICS / QUANT       │
│  (Rails)            │◄────►│   (Python · Anthropic SDK)│────►│   ENGINE (Python)         │
│  • auth / users     │ snap │  • conversational Q&A     │tool │  • factor decomposition   │
│  • portfolios/entries│ shot│  • briefings / narration  │calls│  • risk attribution / VaR │
│  • LOOK-THROUGH      │      │  • scenario narration     │     │  • Monte Carlo / backtest │
│    EXPOSURE ENGINE   │      │  • household memory       │     │  • scenario / what-if     │
│  • Portfolio Snapshot│      └─────────┬─────────────────┘     └──────────┬───────────────┘
│    assembler         │                │                                  │
└─────────┬───────────┘                 │ reads enrichment + snapshot      │ reads enrichment
          │  owns relational spine       ▼                                  ▼
          │              ┌────────────────────────────────────────────────────────┐
          │              │              ENRICHMENT SERVICE (Python)                 │
          │              │  source-agnostic adapter: fundamentals · factors · ESG · │
          │              │  estimates · returns history. Owns enriched-attr store.  │
          │              │  Adapters: [Academic offline] | [FMP] | [EODHD]          │
          │              └───────────────┬────────────────────────────────────────┘
          │                              │
   ┌──────┴───────────┐        ┌─────────┴──────────┐
   │  ETF INGESTION    │        │  MARKET DATA SVC    │  prices + FX, provider-agnostic
   │  (Ruby worker)    │        │  (Python/Ruby)      │  [Yahoo now | FMP/EODHD later]
   │  fetch·parse·import│        └────────────────────┘
   └───────────────────┘
            │
            ▼  external: iShares · Xtrackers · currency API

  ── Shared infra ──────────────────────────────────────────────────────────────
  PostgreSQL (Core spine) · Enrichment DB · AI memory DB + vector store ·
  Redis (queue/cache) · Event bus (Redis Streams) · Object storage · Observability
```

---

## 2. Service Catalog

| # | Service | Tech | Owns data? | Split timing | Core responsibility |
|---|---------|------|-----------|--------------|---------------------|
| 1 | **Core / Portfolio** | Rails 8 | ✅ relational spine + auth | exists | System of record, CRUD, exposure engine, snapshot assembler |
| 2 | **ETF Ingestion** | Ruby worker | writes to Core DB | start merged | Fetch/parse/import ETF holdings |
| 3 | **Market Data** | Python or Ruby | prices/FX (or writes Core) | start merged | Provider-agnostic price + FX adapter |
| 4 | **Enrichment** | Python (FastAPI) | ✅ enriched-attr store | split now | Fundamentals/factors/ESG/estimates/returns; adapter pattern |
| 5 | **Analytics / Quant** | Python (FastAPI) | ❌ stateless | split now | Factor, risk, scenario, Monte Carlo, attribution |
| 6 | **AI Intelligence** | Python (Anthropic SDK) | ✅ conversation + household memory + vectors | split now | Q&A, briefings, narration; calls 4 & 5 as tools |
| 7 | **API Gateway / BFF** | thin (or Core) | ❌ | start merged | Single entry, auth verify, routing |
| – | **Web Frontend** | React 18 + TS | ❌ | exists | SPA (unchanged) |

### 1. Core / Portfolio Service *(Rails — the existing app, trimmed)*
- **Keeps:** users/auth (Devise-JWT), portfolios, entries, the **look-through exposure engine**
  (`holdings_breakdown`, `total_holdings_exposure`, overlap), and **owns the relational spine**
  (`etfs`, `etf_holdings`, `assets`, `exchange_rates`).
- **New responsibility:** the **Portfolio Snapshot assembler** (§3) — the canonical structured object every
  downstream analytical/AI service consumes. This is the single most important new piece of glue.
- **Why it stays Rails:** the exposure math is relational and already optimized; rewriting it buys nothing.

### 2. ETF Ingestion Service *(Ruby worker)*
- The existing `etf_data/` fetchers, parsers, importers + rate limiter, extracted as an independently
  scalable worker. Writes ETF/holdings into the Core spine.
- **Start merged:** it shares Core's data model; keep it as a Core worker process initially. Peel out only if
  scraping load or deploy cadence demands it.

### 3. Market Data Service *(Python or Ruby)*
- Provider-agnostic adapter for **prices + FX**. Today: Yahoo + currency API. Later: FMP/EODHD behind the
  same interface (VISION §6.4).
- **Start merged** with Ingestion or Core; the value is the *adapter contract*, not a separate deployable.

### 4. Enrichment Service *(Python · FastAPI)* **[split now]**
- The source-agnostic adapter for per-security attributes: **fundamentals, factor loadings, ESG/carbon,
  analyst estimates, historical return series**. Date-stamped, tagged with `source` + `as_of`.
- **Owns its own datastore** (these are new attributes keyed by ISIN/PERMNO/GVKEY/ticker, not part of the
  relational spine).
- Adapters: `AcademicSnapshotAdapter` (offline WRDS/Datastream pulls, now) → `FmpAdapter` / `EodhdAdapter`
  (later). The rest of the system never knows which produced a value.
- **Why split now:** Python ecosystem + genuinely new data + the licensing/source story all converge here.

### 5. Analytics / Quant Engine *(Python · FastAPI)* **[split now]**
- **Stateless compute.** Input = Portfolio Snapshot + enrichment; output = computed metrics:
  factor decomposition (FF5+MOM), risk attribution (marginal/component), VaR/ES, drawdown, correlation,
  concentration, Brinson attribution, scenario/what-if, Monte Carlo, historical stress replay.
- No database — pure functions over inputs, horizontally scalable, independently testable. This is where
  VISION §5's "high-value skills" are implemented.
- **Why split now:** this is the quant core; it must be Python and must be unit-tested in isolation.

### 6. AI Intelligence Service *(Python · provider-agnostic LLM adapter; Anthropic first)* **[split now]**
- Orchestrates an LLM: **conversational Q&A, periodic briefings, explain-the-move narration, scenario
  narration.** Exposes Analytics + Enrichment + the Snapshot to the model via **tool use**; **never computes
  numbers itself.**
- **Owns:** conversation history + **household memory** (goals, risk tolerance, prior reasoning) + a vector
  store for retrieval.
- **Model- and provider-agnostic (hard requirement):** all model calls go through a neutral `LLMProvider`
  interface; concrete adapters (`AnthropicProvider` first, then OpenAI/Google/local/…) translate each SDK and
  normalize provider features. Switch model/provider via `AI_PROVIDER` + `AI_MODEL` env — **no code changes**.
  No provider SDK type leaks past the adapter into conversation/tool code.
- Implements **prompt caching** (system prompt + slow-moving reference/snapshot), typed tool schemas, and
  the "clarity-not-advice" guardrail in the system prompt (VISION §7). The Anthropic adapter follows
  `claude-api` best practices; other adapters follow their own provider's.
- **Why split now:** distinct runtime, distinct scaling/cost profile, distinct dependency tree.

### 7. API Gateway / BFF *(thin)*
- Single entry for the SPA: verifies JWT, routes to Core / AI / Analytics, shapes responses.
- **Start merged into Core** (Rails already does auth + routing). Extract a dedicated gateway only if the
  service count grows enough to justify it.

---

## 3. The Portfolio Snapshot — the key contract

The single interchange object that decouples Core from the analytical/AI layers (ties to VISION Phase 1).

- **Produced by:** Core (the snapshot assembler), from positions + look-through exposure.
- **Consumed by:** Analytics (as compute input) and AI (as context).
- **Shape (conceptual):** portfolio id + as-of timestamp; per-position rows; the resolved **look-through
  exposure** (per-security weights, sector, country, currency); and a **provenance block** (which sources +
  as-of dates fed each enriched attribute).
- **Why it matters:** every later feature (briefings, scenarios, attribution) is "snapshot → engine → AI
  narration." Get this contract right and the rest compounds; the services stay loosely coupled behind it.

---

## 4. Data Ownership (the decision that matters most)

**Two owning stores + stateless compute.** Strict per-service databases are *not* worth it here.

- **Core PostgreSQL** owns the **relational spine** (`users`, `portfolios`, `portfolio_entries`, `etfs`,
  `etf_holdings`, `assets`, `exchange_rates`). The exposure engine joins across these constantly — splitting
  them across service DBs would break the joins for no benefit. Ingestion + Market Data write here.
- **Enrichment DB** owns the new per-security attributes (keyed by stable identifier, date-stamped). This is
  genuinely separable new data — own it cleanly.
- **AI memory store** owns conversation/household memory + vector embeddings.
- **Analytics owns nothing** — stateless by design.

> Stricter alternative (note for a future commercial split): extract a **Securities Reference Service** that
> owns `etfs`/`assets`/`etf_holdings`/prices, leaving Core with only user/account data. This is "more
> correct" microservices but forces the exposure engine to assemble constituents over the network. **Not
> recommended now** — revisit only under real scaling or team-boundary pressure.

---

## 5. Communication Patterns

- **Synchronous (REST/JSON):** SPA → Gateway → services; AI → Analytics/Enrichment as **tool calls**;
  Analytics → Enrichment for attributes. Consider gRPC internally only if payloads (full look-through books)
  get heavy; REST is fine for a single-user tool.
- **Asynchronous (event bus — Redis Streams):** decouples ingestion/refresh from downstream work. Key events:
  - `etf.synced` / `holdings.updated` → invalidate snapshot caches, trigger enrichment refresh for new
    constituents.
  - `prices.refreshed` → recompute portfolio values.
  - `enrichment.updated` → invalidate analytics caches.
  - `briefing.scheduled` (cron) → AI service generates the periodic digest.
- **Caching:** snapshot + analytics results cached (Redis); LLM prompt-caching for the reference context.

---

## 6. Cross-Cutting Concerns

- **Auth:** Core issues JWTs (existing Devise-JWT). Internal services trust gateway-verified identity or a
  shared service token; never re-implement user auth per service.
- **Adapter pattern everywhere external:** Market Data, Enrichment, and the LLM all sit behind interfaces so
  sources/models/**providers** swap by config (VISION §6.4). The LLM boundary is **model- and
  provider-agnostic** (hard requirement) — swap Anthropic↔OpenAI↔Google↔local via env, no caller changes.
  This is the through-line that keeps "test now, commercialize later" cheap and avoids model lock-in.
- **Provenance & freshness:** every enriched value carries `source` + `as_of`; the AI must surface staleness
  (lightweight in the sandbox, a guardrail if it ever goes live).
- **Observability:** structured logs + request tracing across the service hops (the AI→Analytics→Enrichment
  chain especially); track Claude token usage / cache-hit rate as first-class metrics.
- **Deployment:** containers (Docker, already in place); Compose for local multi-service dev; the existing
  Kamal/ECS targets extend to per-service deploys. Keep one repo (monorepo) initially — simpler for a solo
  build.
- **Testing:** Analytics/Enrichment unit-tested in isolation; **contract tests** on the Snapshot and the AI
  tool schemas; an eval suite asserting AI-surfaced numbers equal engine output (VISION §6.2).

---

## 7. Migration Path (Strangler from the current monolith)

Incremental — never a big-bang rewrite. Tracks the VISION phasing.

1. **Snapshot assembler in Core** (VISION Phase 1). No new service yet — just the contract. Foundation.
2. **Enrichment Service** stood up with the `AcademicSnapshotAdapter`; backfill the held universe. *(split)*
3. **AI Intelligence Service** for conversational Q&A — consumes the snapshot, prompt caching + tool use.
   First feature that proves the vision (VISION Phase 2). *(split)*
4. **Analytics / Quant Engine** — factor/risk/concentration, exposed as AI tools (VISION Phase 3). *(split)*
5. **Scenario engine** added to Analytics; AI narrates (VISION Phase 4).
6. **Briefings + exposure-weighted news** via event bus + cron (VISION Phase 5).
7. **Tax module** (German ETF tax) — can live in Analytics or a small dedicated service (VISION Phase 6).
8. Extract **Ingestion / Market Data / Gateway** to standalone deployables *only when* load or deploy cadence
   justifies it. Until then they stay merged.

---

## 8. Honest Recommendation

For a single-owner sandbox, the right starting shape is **three deployables, not seven**:

1. **Core (Rails)** — spine + exposure + snapshot + ingestion + market data + gateway, all merged.
2. **Python Analytical Service** — enrichment + quant **started in one process**, split later behind the
   already-defined interfaces.
3. **AI Intelligence Service** — Claude orchestration + memory.

This captures the only boundary that truly pays off now (Ruby ↔ Python ↔ AI) while keeping ops sane. The
seven-service catalog above is the *target* the contracts are designed for — grow into it as load, or a
commercial use case, actually demands. Designing the interfaces correctly today is what makes that growth a
config/extraction exercise rather than a rewrite.
