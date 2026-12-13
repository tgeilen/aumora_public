# Aumora — Vision: Personal AI Wealth Manager

> **Status:** North-star reference document. Captures where Aumora is going, not a spec of what is built today.
> **Audience:** The owner (a financially well-educated, personal-use user) and any future contributor/agent.
> **Last meaningful update:** 2026-06.

---

## 0. The North Star

Aumora should become a **personal AI wealth manager / single-family-office in software** that delivers
**world-class clarity, risk insight, and scenario modeling** across the owner's entire wealth — built on the
right datasets, rigorous calculation methods, and structured portfolio attributes.

It is **clarity, not advice**. It explains what is true about the portfolio and what it means. It does not
recommend specific buys/sells or attempt market timing. (See §7.)

The defining advantage: Aumora already resolves ETFs down to their **individual constituent securities**.
Every company-level dataset can therefore be *aggregated up* through look-through weights into a
portfolio-level metric that retail tools never expose. The look-through engine is the moat — everything
here amplifies it.

---

## 1. Current State (brief)

A full-stack ETF portfolio tracker (Rails 8 API + React/TypeScript) whose core value is **look-through
exposure analysis**.

- **Holdings:** multiple portfolios; ETF positions (shares + purchase price) and direct stock holdings.
- **Look-through engine:** `total_holdings_exposure`, `holdings_breakdown`, `etf_holdings_breakdown`,
  `asset_holdings_breakdown` — break ETFs into constituents, weighted by position size.
- **Diversification:** sector and country breakdowns; top-holdings view; ETF overlap / similarity matrix;
  concentration (effective-N, top-N look-through weight).
- **Performance:** P&L, cost basis, value series, benchmark comparison.
- **Enrichment (analytical service, live):** blended look-through valuation — trailing/forward P/E, PEG,
  P/B, EV/EBITDA, dividend yield, ROE, margin, debt/equity — per-sector valuation breakdown, and market-cap
  distribution, all over a Yahoo-backed fundamentals cache with honest coverage reporting.
- **Risk analytics (analytical service, live):** returns-based vol, beta, correlation, Sharpe/Sortino,
  drawdown, and historical VaR/ES vs MSCI ACWI, plus portfolio-theory charts (Markowitz frontier, underwater
  drawdown, return distribution, return-correlation heatmap).
- **Data pipeline:** scrapes iShares + Xtrackers holdings; Yahoo Finance prices + fundamentals; multi-currency
  → USD; normalized & de-duplicated asset identifiers; date-stamped holdings snapshots.

This is a solid **deterministic computation layer** with the **enrichment layer** now live (valuation + risk).
The vision builds the remaining enrichment (factors/ESG/academic data) and the **intelligence layer** on top.

---

## 2. Target State — Three Layers

```
┌─────────────────────────────────────────────────────────────┐
│  INTELLIGENCE LAYER  (AI: narrate, explain, answer, brief)    │  ← new
│  Conversational Q&A · Periodic briefings · Scenario narration │
├─────────────────────────────────────────────────────────────┤
│  ENRICHMENT LAYER    (structured per-security attributes)     │  ← new
│  Fundamentals · Factors · ESG/carbon · Estimates · Risk stats │
├─────────────────────────────────────────────────────────────┤
│  COMPUTATION LAYER   (deterministic engine — exists today)    │  ← have
│  Look-through exposure · Breakdowns · Overlap · Performance   │
└─────────────────────────────────────────────────────────────┘
```

**The single most important architectural rule:**
**The engine computes. The AI narrates, contextualizes, and answers — it never calculates portfolio
numbers itself.** The LLM is fed *computed, structured facts* and interprets them. This eliminates
hallucinated figures and keeps every number auditable. (See §6.)

---

## 3. Available Datasets (TUM access) → Role in Aumora

Accessed via UB TUM / Lehrstuhl Finanzmanagement. **Personal research use only.** Realistic integration
pattern is **offline, one-time enrichment** baked into the local DB — not live redistribution (see §8).

| Dataset (source) | Grain | Role in Aumora |
|---|---|---|
| **Compustat** N.A. & Global (S&P) | Company fundamentals | Blended valuation/quality, margins, leverage |
| **CRSP** 1925 US | Daily/monthly returns, survivor-bias-free | Risk metrics, factor construction, backtesting |
| **CRSP/Compustat Merged (CCM)** | Linked market + fundamentals | Fama-French factors, anomaly/factor tilts |
| **I/B/E/S** (Refinitiv) | Analyst estimates & ratings | Forward P/E, expected growth, rating distribution |
| **Worldscope** (Refinitiv) | Global fundamentals, 120+ countries | Non-US fundamentals look-through |
| **ExecuComp** (S&P) | Executive pay, S&P 1500 | Governance red-flags in top holdings |
| **ISS ESG** | ESG scores, governance, emissions | ESG/carbon look-through, controversy flags |
| **Datastream** (LSEG Eikon) | 40M+ instruments, macro, FX, rates | Macro context, FX curves, multi-asset history |
| **Asset4 / Refinitiv ESG** | ESG pillars, 9k+ firms from 2002 | Alternative ESG source / cross-check |
| **Orbis** (BvD) | 300M+ private companies | (Niche) private-holding context if ever relevant |
| **RavenPack** | Classified news events + sentiment | Exposure-weighted news & event feed |
| **Bloomberg Terminal** | Real-time, fixed income, macro | Reference/spot-check; terminal-only, not an API |
| **DATEV** | German tax software & rules | German ETF tax logic (Vorabpauschale etc.) |
| **Financial Modeling Prep / EODHD** (commercial, future) | API-first: prices, fundamentals, ETF holdings | Live/commercial path — REST APIs, commercially licensable |

---

## 4. Target Features — Capability Pillars

### Pillar A — Look-Through Enrichment (extends `total_holdings_exposure` almost unchanged)
Attach a per-security attribute, aggregate by look-through weight, expose at portfolio + sector level.

- **Blended fundamentals & valuation** — weighted P/E, P/B, ROE, margins, debt/equity, dividend yield.
  *"Your true portfolio P/E is 21.4; your tech sleeve trades at 30× vs. energy at 9×."*
- **ESG & carbon footprint** — weighted carbon intensity, ESG-pillar scores, % in poorly-governed names,
  controversy flags.
- **Analyst forward view (I/B/E/S)** — forward P/E, expected EPS growth, consensus rating distribution.
- **Income projection** — expected dividend income from look-through holdings, yield on cost.

### Pillar B — Risk Analytics & Decomposition
- **Concentration** — Herfindahl/effective-number-of-holdings on the *true* (look-through) book, not the
  fund count.
- **Factor exposure (Fama-French 5 + momentum, via CCM)** — value/growth, size, profitability, investment,
  momentum tilts. *"Large-cap growth tilt with a slight momentum loading."*
- **Volatility, beta, correlation matrix** of true holdings; marginal contribution to risk per
  position/sector.
- **Drawdown & tail risk** — historical max drawdown, Value-at-Risk / Expected Shortfall.
- **Currency exposure** — *look-through* FX exposure (where the revenue/listing actually is), not just the
  fund's trading currency.
- **Active share / overlap** — redundancy across ETFs (you have overlap; add active-share vs a chosen
  benchmark).

### Pillar C — Scenario Modeling & Simulation (the headline differentiator)
- **What-if position changes** — add/remove/resize a holding and recompute the full exposure delta.
- **Rebalancing simulation** — model a target allocation and show the trades + resulting exposure/risk.
- **Macro & market shocks** — apply factor/sector/rate/FX shocks and estimate portfolio impact
  (e.g. *"+200bps rates, −15% tech"*).
- **Historical stress windows** — replay current composition through 2008, 2020-Q1, 2022 using CRSP/
  Datastream series.
- **Monte Carlo wealth projection** — probabilistic forward paths toward goals; *"probability of reaching
  €X by year Y."*
- **Tax-aware scenarios** — after-tax outcome of a sale, tax-loss-harvest candidates (§ Pillar E).

### Pillar D — Intelligence Layer (AI)
- **Conversational Q&A** over the computed facts — *"Am I overexposed to US tech?" "What changed since last
  quarter?" "Which ETFs overlap most?"*
- **Periodic briefings** — scheduled weekly/monthly digest: what moved, concentration drift, exposure-
  weighted news, factor-tilt shifts. (This is the "office" function — proactive synthesis.)
- **Explain-the-move attribution** — decompose a period's return by sector/factor/holding and narrate it.
- **Household memory** — persists goals, risk tolerance, prior reasoning and decisions, so the advisor is
  not amnesiac each session.

### Pillar E — Tax Intelligence (German, personal)
- German ETF taxation: **Vorabpauschale**, **Teilfreistellung**, Abgeltungssteuer + Soli; after-tax return
  reporting; tax-loss-harvesting candidates; projected annual tax from current holdings.
  (Built from the rule-set, using cost-basis data already tracked.)

---

## 5. High-Value Analytical "Skills" for an Educated User

A focused catalogue of the sophisticated capabilities worth prioritizing — these are where the tool earns
"world-class" for a quant-literate owner:

1. **Look-through factor decomposition** — regress true holdings on FF5+MOM; show loadings + tracking
   error vs benchmark.
2. **Risk attribution** — marginal & component contribution to risk by position, sector, factor, currency.
3. **Brinson-style performance attribution** — allocation vs. selection effect vs. a benchmark.
4. **Blended valuation dashboard** — portfolio + per-sleeve P/E, EV/EBITDA, FCF yield, PEG; vs. history and
   vs. benchmark.
5. **Scenario engine** — deterministic shocks + Monte Carlo, with the AI narrating implications.
6. **Concentration & redundancy** — effective N, top-N weight, pairwise ETF overlap, active share.
7. **Look-through currency & geography of *revenue*** — true economic exposure, not domicile.
8. **Tax-optimized lens** — after-tax returns, harvest candidates, Vorabpauschale projection.
9. **Income & cash-flow modeling** — dividend projection, yield-on-cost, coverage trends.
10. **ESG/carbon transparency** — footprint, score distribution, controversy and governance flags.
11. **Exposure-weighted intelligence feed** — news/events ranked by *your* exposure × relevance × sentiment.
12. **Quarterly review generator** — a coherent, written portfolio review tying all of the above together.

---

## 6. Best-Practice Implementation

### 6.1 Determinism boundary (non-negotiable)
- All portfolio math lives in the **computation/enrichment layers** (Ruby services / SQL), is **unit-tested**,
  and is the single source of truth.
- The **AI layer receives computed facts** and produces language. It must not invent or recompute numbers.
- Implement AI access to data via **tool use**: expose analysis methods (exposure, breakdown, scenario,
  risk) as tools the model calls, and/or assemble a **structured "portfolio snapshot" context document**.
  Prefer tools for anything parameterized (scenarios, filters); prefer a cached snapshot for the standing
  state.

### 6.2 LLM patterns (intelligence layer)
- **Model- and provider-agnostic (hard requirement):** the LLM call sits behind a neutral `LLMProvider`
  adapter — conversation and tool-orchestration code never touches a provider SDK directly. Switching model
  *and* provider (Anthropic/OpenAI/Google/local/…) is a config/env change (`AI_PROVIDER` + `AI_MODEL`), not a
  code change; adding a new provider is one new adapter. Each adapter normalizes provider-specific features
  (prompt caching, tool-schema shape, structured outputs, thinking) behind the neutral interface. Same
  source-agnostic philosophy as the enrichment adapter (§6.4), now mandatory at the LLM boundary.
- **Prompt caching:** cache the system prompt + slow-moving reference data (enrichment snapshots, dataset
  provenance, household profile). Keep the volatile per-query facts outside the cache. The main cost/latency
  lever where a provider supports it; the adapter no-ops it where it doesn't.
- **Tool use / structured outputs:** define typed tools for the engine's capabilities; validate tool inputs
  server-side; return compact JSON the model can cite. The adapter maps the neutral tool spec to each
  provider's tool-calling shape.
- **Memory:** persist household profile (goals, risk tolerance, constraints) and conversation/decision
  history; feed a compacted summary into context.
- **Model choice:** default to the cheapest capable model for short Q&A (today `claude-haiku-4-5`); step up
  to a more capable model for reasoning-heavy synthesis (briefings, attribution, scenario narration) — a
  config change, since the layer is provider-agnostic.
- **Evaluations:** maintain a test set asserting that AI-surfaced numbers exactly match the deterministic
  engine, and that the "no advice" guardrail holds. Treat regressions as bugs.

### 6.3 Data provenance & freshness (critical for trust)
- Every enriched attribute carries a **source + as-of date**. The AI must state staleness
  (*"ESG scores as of 2024-Q3"*) and never present a stale figure as live.
- Extend the existing `last_*_sync_at` habit to **every** enriched attribute, not just ETF holdings.
- Keep live data (prices, FX) clearly separated from snapshot/academic data (fundamentals, factors, ESG).
- Cross-check overlapping sources where possible (e.g. ISS ESG vs Asset4) and flag disagreement rather than
  silently picking one.

### 6.4 Enrichment pipeline — source-agnostic by design
- **Build the enrichment layer as a swappable adapter** behind a common interface. Each backend (academic
  offline snapshot, FMP, EODHD, …) implements the same contract; the intelligence layer never knows which
  source produced an attribute. This is the migration path: **academic snapshots for testing now →
  FMP/EODHD for live/commercial use later**, as a config/adapter change rather than a rewrite.
- One-time / periodic **offline import** of academic-dataset attributes for the universe of securities the
  owner's ETFs actually hold (a bounded, manageable set — not the whole market). Commercial APIs (FMP/EODHD)
  can later fetch the same attributes on demand or on a schedule.
- Key everything on stable identifiers (ISIN / CRSP PERMNO / Compustat GVKEY / ticker) with a mapping table;
  reuse the existing identifier-normalization discipline.
- Store enrichment as date-stamped snapshots alongside ETF holdings snapshots so historical analysis stays
  consistent — and so a stale academic value and a fresh API value are distinguishable by their as-of date.

### 6.5 Calculation rigor
- Use **survivor-bias-free** series (CRSP) for any historical/backtest claim.
- Standardize fundamentals across accounting standards (Worldscope/Compustat Global) before aggregating.
- Be explicit about weighting conventions (market value vs. cost) and document them next to each metric.
- Annotate every metric with its method so the AI can explain *how* it was computed if asked.

---

## 7. Guardrail: Clarity, Not Advice

Encode this in the system prompt **and** the UI framing. It is a design feature, not a disclaimer — the
honest version is more useful and more trustworthy.

- ✅ Describe state · explain mechanics · quantify and decompose risk · run scenarios the user specifies ·
  answer factual questions about the portfolio.
- ❌ Recommend specific buys/sells · time the market · forecast prices · imply guaranteed outcomes.

Scenario modeling is explicitly **in scope** — the user drives the assumptions; Aumora computes and explains
the consequences. The line is between *"here is what would happen if you did X"* (clarity) and *"you should
do X"* (advice).

---

## 8. Constraints & Honest Notes

**Current scope: personal capabilities sandbox.** The aim right now is to test what the technology can do,
not to drive real transactions — so **stale data is acceptable** and the freshness rigor in §6.3 is a
lightweight "where from / as-of when" label rather than a guardrail. The notes below matter mainly *if/when*
this becomes a live or commercial tool.

- **Two data tiers, one interface (§6.4):**
  - *Academic (now, testing):* WRDS/Compustat/CRSP, Datastream/Eikon, Bloomberg, RavenPack — licensed for
    **personal research**, generally **forbidding production/redistribution**. Use via offline enrichment in
    the local DB; keep strictly personal. Fine for a sandbox; **not** a basis for a commercial product.
  - *Commercial (future, if needed):* **Financial Modeling Prep / EODHD** — API-first, commercially
    licensable, cover prices + fundamentals + ETF holdings. The intended upgrade path for live/commercial
    use. The adapter design means switching tiers is a config change, not a rewrite.
- **Bloomberg / Eikon are terminals**, not APIs you wire into Rails. Use them for reference, spot-checks, and
  one-off pulls — not automated integration.
- **Freshness mismatch:** academic data is snapshot/slow-moving; prices are live. Acceptable in the sandbox;
  provenance tagging (§6.3) keeps it honest and makes the eventual commercial swap clean.
- **No commercial use *today*.** This is a single-owner tool. If that changes, revisit the licensing tier
  before shipping — moving to FMP/EODHD is the prerequisite for any commercial scenario.

---

## 9. Suggested Phasing

1. **Enrich + assemble.** Import fundamentals for the held universe; build the structured **portfolio
   snapshot** assembler (computed facts + provenance). *Foundation for everything.*
2. **Conversational Q&A.** Wire the snapshot to Claude with the "clarity not advice" prompt + prompt caching.
   Smallest feature that proves the whole vision.
3. **Risk & factor analytics.** Add factor decomposition, risk attribution, concentration on the true book.
4. **Scenario engine.** What-if, shocks, historical stress, Monte Carlo — with AI narration.
5. **Periodic briefings & exposure-weighted news.** The proactive "office" function.
6. **Tax intelligence.** German ETF tax lens over existing cost-basis data.

> Rule of thumb: each later phase is the **same machinery** (snapshot → engine → AI narration) applied on a
> schedule, a trigger, or with extra parameters. Build the foundation well and the rest compounds.
