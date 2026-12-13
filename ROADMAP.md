# Aumora — Implementation Roadmap

> **Status:** Execution plan for the [[VISION.md]] AI-wealth-manager build-out, realizing
> `ARCHITECTURE_TARGET.md`. Companion to `ARCHITECTURE.md` (current state).
> **Hard constraints (non-negotiable):**
> 1. **Everything stays in this one repo (monorepo).**
> 2. **CI/CD to the Coolify Hetzner VM via GitHub keeps working end-to-end.**
> **Last meaningful update:** 2026-06 (M2 valuation breadth + M4 risk analytics underway).

---

## 0. The Deployment Invariant (read first)

Every milestone below preserves the current deploy mechanics:

- **`docker-compose.yaml` remains the single source of truth Coolify deploys.** A new service is added by
  (a) a subfolder under `services/` with its own `Dockerfile`, and (b) one more block in `docker-compose.yaml`
  with `build: ./services/<name>` on the **external `coolify` network**. That is the entire topology change.
- **Internal services stay internal.** Only Core (Rails) keeps the public domain via Coolify's proxy. Python
  services use `expose:` (not `ports:`/domains) and are reached by **service name on the `coolify` network**
  (e.g. `http://analytical:8000`). This is also the security boundary.
- **GitHub → Coolify** redeploy-on-push is unchanged. **GitHub Actions** gains *additional* jobs (Python
  lint/test) gated by **path filters** so Ruby jobs only run on Ruby changes and vice-versa.
- **`.dockerignore` excludes `services/`** from the Rails build context, keeping the Rails image lean and its
  layer cache stable when Python code changes.
- **Secrets** (ANTHROPIC_API_KEY, data-provider keys, inter-service token) are Coolify-managed env vars,
  injected per service in the compose `environment:` block — same pattern as today's `DATABASE_URL` etc.
- **Data stores:** start with the existing Postgres for new data too, using **separate schemas/databases**
  (enrichment, ai_memory) rather than separate instances. Redis is already present for queue/cache/events.

> Net effect: the repo grows folders and the compose file grows service blocks. Coolify keeps doing exactly
> what it does today.

---

## 1. Target Monorepo Layout

Rails **stays at the repo root exactly as-is** (do not move it — that would break the root `Dockerfile` and
Coolify's `build: .`). New services live under `services/`.

```
aumora/
├── app/ config/ db/ ...        # Rails Core — unchanged location
├── Dockerfile                  # Rails image (build context = repo root)
├── docker-compose.yaml         # ← grows one block per new service
├── .dockerignore               # ← add: services/ , **/__pycache__ , .venv
├── .github/workflows/ci.yml    # ← grows Python jobs w/ path filters
└── services/
    ├── analytical/             # Python · FastAPI (enrichment + quant, merged to start)
    │   ├── Dockerfile
    │   ├── pyproject.toml
    │   └── app/
    └── ai/                     # Python · Anthropic SDK (Q&A, briefings, memory)
        ├── Dockerfile
        ├── pyproject.toml
        └── app/
```

This realizes the **3-deployable starting shape** from `ARCHITECTURE_TARGET.md` §8: Core + one analytical
service + AI service. The 7-service target is reached later by peeling subfolders out — same pattern.

---

## 2. Milestones

Each milestone is shippable on its own and leaves `main` deployable. Mapped to VISION phases + target
services.

| # | Milestone | New deployable? | Deploy change | VISION phase |
|---|-----------|-----------------|---------------|--------------|
| **M0** | Monorepo + CI scaffolding | no | `.dockerignore`, CI path filters | — |
| ~~**M1**~~ ✅ | ~~Portfolio Snapshot assembler (in Core)~~ **DONE** | no | none | Phase 1 |
| ~~**M2**~~ ✅ | ~~Analytical service (Yahoo enrichment + blended valuation + Analytics UI)~~ **COMPLETE** | yes | +1 compose block, +Python CI | Phase 2–3 |
| **M3** | AI Intelligence service (conversational Q&A) | **yes** | +1 compose block, +ANTHROPIC key | Phase 2 |
| **M4** 🟡 | Risk & factor analytics *(returns-based risk + charts done; factor/attribution remain)* | no | none | Phase 3 |
| **M5** | Scenario engine | no | none | Phase 4 |
| **M6** | Briefings + exposure-weighted news | no | events (Redis) + cron | Phase 5 |
| **M7** | German ETF tax module | no | none | Phase 6 |
| **M8** | Extract further services *(only if needed)* | maybe | +compose blocks | — |

---

### M0 — Monorepo & CI scaffolding *(no features, de-risks everything)*
**Goal:** prove multi-service can be added without disturbing the live deploy.
- Add `services/` directory (empty placeholder + README).
- Update `.dockerignore` to exclude `services/`, `**/__pycache__`, `**/.venv`.
- Refactor `ci.yml`: wrap existing Ruby jobs with `paths:` filters; add a no-op `services/**` job stub.
- **Verify:** push to `main`, confirm Coolify redeploys Core unchanged and CI is green.
- **Deploy change:** none to topology. This milestone is the safety net.

### M1 — Portfolio Snapshot assembler *(pure Rails — the foundation)* — ✅ DONE (2026-06)
**Goal:** build the canonical contract every later service consumes (ARCH §3).
- ✅ `app/services/portfolio_snapshot.rb` assembles a structured snapshot from positions + look-through
  exposure (reuses `total_holdings_exposure` / `holdings_breakdown`): per-position rows, per-security
  weights, sector/country, plus a `provenance` block (`source`+`as_of`) and `data_quality` coverage signals.
- ✅ Forward-compat hooks for M2: empty `enrichment: {}` per security + `provenance.enrichment` categories
  marked `"not_loaded"`. (Currency exposure deferred — no per-security listing currency in schema; prices
  are canonical USD.)
- ✅ `GET /api/v1/portfolios/:id/snapshot`; unit-tested in `test/services/portfolio_snapshot_test.rb`.
- **Deploy change:** none (Rails-only), as planned.

### M2 — Analytical service *(first new deployable)* — ✅ COMPLETE (2026-06)
**Goal:** stand up the Python analytical service (enrichment + quant merged, ARCH §8) with UI.
- ✅ `services/analytical/` — FastAPI app; `POST /metrics/valuation` takes snapshot securities, returns
  computed metrics; `GET /health` for the container healthcheck.
- ✅ **Enrichment adapter** behind a swappable interface (`app/enrichment/base.py`); live impl is
  `YahooAdapter` (yfinance). `FmpAdapter`/`EodhdAdapter`/academic slot in later without touching callers
  (VISION §6.4). Identifier resolver targets the resolvable equity subset; coverage always reported.
- ✅ First metric: **blended valuation** — harmonic-mean P/E & P/B, weighted-mean dividend yield, with
  per-metric coverage over the equity book (not total portfolio weight).
- ✅ Core integration: `app/services/analytical_client.rb` (HTTParty) + `GET /api/v1/portfolios/:id/valuation`
  + graceful 503 on outage.
- ✅ **Deploy wiring:** `analytical` block in `docker-compose.yaml` (`build: ./services/analytical`,
  internal `expose: 8000`, `DATABASE_URL` env, `mem_limit: 512m`); Python CI job; `.dockerignore` excludes
  `/services/` from Rails image. `bin/dev` uses foreman to run all 4 processes (web, vite, worker,
  analytical).
- ✅ **Deployed & verified on Coolify.**
- ✅ **Scale fix:** materiality threshold (default 10 bps) + `max_holdings` cap keeps live fetches bounded
  for 1500+ constituent portfolios.
- ✅ **Persistent fundamentals cache:** `asset_fundamentals` table in Postgres; `DatabaseBackedAdapter`
  serves from DB (fast path), falls back to live Yahoo on miss and saves the result. Eliminates per-request
  Yahoo fetching after initial population. `rails analytical:refresh_fundamentals` runs a multi-pass batched
  refresh (25 tickers/batch, 4 s delay) safe from rate-limiting.
- ✅ **Name-based identifier resolution:** `asset_identifier_mappings` table maps iShares internal
  identifiers → Yahoo tickers + ISINs via `yf.Search` + string-similarity scoring (e.g. `NOKIA→NOKIA.HE`,
  `ABBN→ABBN.SW`). `POST /enrichment/resolve_names` endpoint; `rails analytical:resolve_names` task. ~64%
  of equity assets mapped; Yahoo data quality ceiling ~65% of equity book weight for international portfolios
  (Compustat Global / Worldscope needed for better non-US coverage — M4 Enrichment work).
- ✅ **Analytics tab UI:** new `Analytics` tab in `PortfolioDetail` showing blended P/E, P/B, dividend yield
  tiles with coverage bars (equity book % + total portfolio %), info tooltips with formulas, and a coverage
  stats card (source + as-of provenance).
- Tests: `services/analytical/tests/` (offline/stubbed) + `test/services/analytical_client_test.rb`.

**M2+ enhancements (post-completion, 2026-06):**
- ✅ **Extended valuation:** 9 blended metrics now — trailing & forward P/E, PEG, P/B, EV/EBITDA, dividend
  yield, ROE, profit margin, debt/equity (harmonic mean for multiples, weighted-arithmetic for
  quality/income). New columns on `asset_fundamentals`.
- ✅ **Per-sector breakdown:** blended P/E/P/B + value/weight per sector, each row an expandable dropdown of
  its largest look-through holdings (value, weight, P/E, P/B).
- ✅ **Market-cap distribution:** large/mid/small split (USD-defined buckets) from cached `market_cap`.
- ✅ **Concentration (Total tab):** effective-N (1/Herfindahl), top-5/10 look-through weight — pure Rails.
- ✅ **Rate-limit resilience:** `RateLimitedError` boundary so the valuation path serves the DB cache when
  Yahoo throttles; negative cache (`status` column, 7-day TTL) stops dead tickers being re-fetched every run.

### M3 — AI Intelligence service *(conversational Q&A — proves the vision)*
**Goal:** the headline feature (VISION Phase 2) with the "engine computes / AI narrates" rule enforced
topologically, and the LLM boundary **model- and provider-agnostic** from day one (VISION §6.2).
- `services/ai/` — Python. Consumes the snapshot (from Core) + calls Core's read endpoints **as tools**;
  never computes numbers itself.
- **Provider-agnostic LLM adapter (hard requirement):** a neutral `LLMProvider` interface; `AnthropicProvider`
  first, OpenAI/Google/local later. Switch model *and* provider via `AI_PROVIDER` + `AI_MODEL` env — **no code
  changes**. No provider SDK type leaks into conversation/tool code. (Built as the first step of slice 2.)
- Implement **prompt caching** (system prompt + reference/snapshot), typed **tool schemas**, the
  **clarity-not-advice** system prompt (VISION §7), and **household memory** (conversation + goals/risk
  tolerance) — owned by **Rails Core DB** (AI service stays stateless).
- Frontend: add a chat surface (new React page/panel) talking to the AI service via Core/gateway.
- **Deploy change:** add `ai` block to compose (`build: ./services/ai`, `expose:`, internal only, the active
  provider's key env — `ANTHROPIC_API_KEY` today). Add CI job gated on `services/ai/**`. Conversation/profile
  persistence lives in Core's DB.
- **Verify:** end-to-end ask-a-question flow in the deployed app; check token/cache-hit metrics.

### M4 — Risk & factor analytics *(grow analytical service)* — 🟡 IN PROGRESS (2026-06)
**Method (decided):** returns-based, measuring the portfolio *as it stands now* — current weights held
constant and replayed through history (purchase dates ignored, they're unreliable). Rails assembles the
price series; the analytical service does the statistics. Holdings-level covariance deferred (1500-name
matrix, same coverage ceiling) in favour of a tractable instrument-level model.
- ✅ **Concentration:** effective-N + top-N look-through weight (shipped with M2+, on the Total tab).
- ✅ **Returns-based risk** (`POST /metrics/risk`, `app/metrics/risk.py`): fixed-weight portfolio return
  series (`Σwᵢrᵢ`, benchmark-calendar aligned, forward-filled); per 1Y/3Y window → annualized return &
  volatility, **beta / correlation / R²** vs MSCI ACWI, **Sharpe / Sortino**, max & current drawdown,
  **1-day historical VaR / Expected Shortfall** (95/99). Honest coverage reporting; pure numpy, offline-tested.
- ✅ **Risk charts** (`charts` block): **Markowitz risk–return scatter** with a numpy Monte-Carlo efficient
  frontier (min-variance / max-Sharpe), **underwater drawdown**, **daily-return distribution** with VaR
  markers, **return-correlation heatmap** of held instruments. Outlier Zoom/Full toggle.
- ✅ **Rails wiring:** `PortfolioRiskAssembler` (Yahoo + iShares NAV fallback, 12 h series cache, ACWI
  benchmark) + `GET /api/v1/portfolios/:id/risk`; graceful 503.
- ⬜ **Remaining:** Fama-French factor decomposition (needs CCM/academic data), risk attribution
  (marginal/component contribution), Brinson allocation-vs-selection, look-through currency exposure.
- ⬜ Expose all of the above as AI tools (M3). **No new deployable.**

### M5 — Scenario engine *(grow analytical service)*
What-if position changes, rebalancing sim, macro/factor shocks, historical stress replay, Monte Carlo wealth
projection. AI narrates. **No new deployable.**

### M6 — Briefings + exposure-weighted news *(the "office" function)*
- Periodic digest generated by the AI service on a schedule; exposure-weighted news/events feed.
- Scheduling via existing **sidekiq-cron** in Core (emits a `briefing.scheduled` event) or a scheduler in the
  AI service. Async via **Redis Streams** events (`etf.synced`, `holdings.updated`, `enrichment.updated`).
- **Deploy change:** none new to deploy (Redis already present); just wiring + cron entries.

### M7 — German ETF tax module *(Vorabpauschale / Teilfreistellung)*
After-tax returns, tax-loss-harvest candidates, projected annual tax over existing cost-basis data. Lives in
the analytical service (or a small dedicated module). **No new deployable.**

### M8 — Further extraction *(only when load/commercial case justifies)*
Peel enrichment out of analytical; extract Ingestion / Market Data / a dedicated Gateway; optionally swap the
enrichment adapter to **FMP/EODHD** for a commercial path. Each = new `services/<name>/` + compose block +
CI job. Contracts already exist, so these are extractions, not rewrites. Revisit only under real pressure.

---

## 3. CI/CD Evolution (keeping it green)

**`ci.yml` grows, never breaks:**
- Existing `scan_ruby` / `scan_js` / `lint` / `test` jobs gain `paths:` / path-filter guards so they run on
  Ruby/root changes.
- Add per-service Python jobs (ruff + pytest) gated on `services/<name>/**`.
- Keep a `required checks` set that's accurate so PRs aren't blocked by jobs that legitimately skip.

**Coolify (unchanged mechanics):**
- Still watches `main`, still builds from `docker-compose.yaml`, still uses the `coolify` network + proxy.
- Multi-service is native to Coolify's Docker-Compose deployment — it builds each service's context and runs
  them together. Public domain stays mapped to Core; Python services remain internal.
- Per-service rebuilds happen on push; acceptable for a solo tool. Optimize (build caching / change
  detection) only if rebuild time becomes annoying.

---

## 4. Sequencing Logic

```
M0 (safety net) → M1 (snapshot contract) → M2 (analytical svc) → M3 (AI Q&A)
                                                  └──────────────┬───────────────┘
                                              then breadth: M4 risk → M5 scenarios
                                                            → M6 briefings → M7 tax
                                                            → M8 extract (if ever)
```

- **M0–M1 carry no deployment risk** (Rails-only) — do them first to lock the foundation.
- **M2 is the moment the topology first changes** — treat it as the proving milestone for "monorepo +
  multi-service + Coolify still works." Once M2 deploys cleanly, every later service is the same recipe.
- **M3 delivers the first real wow** (talk to your portfolio) on top of that proven pipe.
- M4–M7 are breadth on existing deployables — pure feature velocity, no infra risk.

> Golden rule, restated: **a new capability is a folder + a compose block + a CI job.** If a milestone ever
> needs more than that to deploy, stop and reconsider — the constraint is that Coolify keeps deploying one
> compose file from one repo.
