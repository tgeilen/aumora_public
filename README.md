# Aumora

**See what your ETFs actually own.** Aumora opens every fund in a portfolio down to the companies inside, merges them with directly held stocks, and shows real exposure, what drives risk and return, and where the portfolio could go. An AI agent answers questions about it with numbers computed on the actual positions.

Live demo, no sign-up: [aumora.tobigeilen.com](https://aumora.tobigeilen.com)

## Features

**Look-through exposure**
- Every ETF opened to its published holdings (700+ iShares funds) and combined with direct stocks, so each company counts once at its real weight
- Company, sector and country exposure, with the direct vs. via-ETF split per holding
- "Where your money actually goes": a flow chart from positions to the companies inside
- Concentration: top-5 weight and effective number of holdings

**Overlap and risk**
- Pairwise ETF overlap with the exact shared holdings
- Correlation matrix with near-duplicates flagged and the best diversifiers named
- Risk attribution: each position's share of portfolio risk next to its weight
- Volatility, beta, Sharpe ratio, drawdowns, value at risk, risk–return against the efficient frontier

**Performance and valuation**
- Portfolio value against S&P 500, MSCI World, Nasdaq or DAX
- Return attribution by holding and into price, dividends and currency; daily movers
- Blended P/E, P/B and dividend yield of everything underneath
- Compare tab: funds and stocks side by side, company financials (Yahoo, SEC EDGAR)

**Ask (AI agent)**
- Plain-language questions answered with tool calls into the portfolio engine: the model narrates, the engine computes
- What-if trades, market shocks, Monte Carlo wealth projections with goal probabilities
- Proposes portfolio edits that are only saved after the owner accepts them
- Conversations and household memory (goals, risk tolerance) persist across sessions
- Provider-agnostic LLM layer (Anthropic, DeepSeek) switched by config only

**Everything else**
- Privacy mode (hide amounts, keep percentages) and 10 display currencies
- Public read-only demo: a shared sample portfolio, writes refused, chat answers replayed from real recorded AI answers
- Admin panel: accounts are created by hand (no public sign-up), passwords reset, users removed
- iOS app (separate repository) on the same API

## Architecture

```
            ┌──────────────────────────────┐
 browser ──▶│ web: Rails 8 API + React SPA │──▶ PostgreSQL, Redis
            │ (Vite, served by Thruster)   │
            └──────┬──────────────┬────────┘
                   │              │ POST /chat (streamed NDJSON)
                   ▼              ▼
   analytical: FastAPI      ai: FastAPI LLM agent
   risk, projections,       tool calls back into
   market data (Yahoo,      Rails (read + what-if
   SEC EDGAR)               endpoints, per-turn JWT)

 worker: Sidekiq + sidekiq-cron (holdings sync, prices, cache warm-up,
         demo answer recording)
```

- **Rails Core** owns users, portfolios, holdings, the look-through engine, scenarios and all persistence.
- **analytical** (`services/analytical`) computes risk metrics, Monte Carlo projections and fetches market data.
- **ai** (`services/ai`) runs the chat agent; it never computes figures itself, it fetches them through tools.

More in [ARCHITECTURE.md](ARCHITECTURE.md), [ARCHITECTURE_TARGET.md](ARCHITECTURE_TARGET.md), [ROADMAP.md](ROADMAP.md) and [VISION.md](VISION.md).

## Tech stack

| Layer | |
|---|---|
| Backend | Ruby 3.3.7, Rails 8 (API), Devise + devise-jwt, PostgreSQL, Redis, Sidekiq, sidekiq-cron |
| Frontend | React 18, TypeScript, Vite, TanStack Query, Recharts, Bootstrap |
| Services | Python 3.12, FastAPI, NumPy, yfinance; Anthropic and OpenAI-compatible SDKs |
| Deployment | Docker Compose (web, worker, analytical, ai), GitHub Actions CI |

## Running locally

Prerequisites: Ruby 3.3.7, Node 18+, PostgreSQL, Redis, Python 3.12.

```bash
bundle install
npm install
bin/rails db:prepare
bin/rails etf_data:import_ishares_etfs     # the iShares fund list (db/seed_data)

# Python services (optional: analytics and the AI chat)
for s in analytical ai; do (cd services/$s && python -m venv .venv && .venv/bin/pip install -r requirements.txt); done

gem install foreman   # bin/dev runs Procfile.dev with it
bin/dev               # Rails :3000, Vite, Sidekiq, analytical :8000, ai :8001
```

Then open http://localhost:3000.

```bash
bin/rails demo:setup                          # public demo account, sample portfolio, recorded answers
bin/rails users:grant_admin EMAIL=you@example.com   # admin rights for user management at /admin
```

### Environment

| Variable | Used for |
|---|---|
| `DATABASE_URL` or `DATABASE_HOST` / `_PORT` / `_USERNAME` / `_PASSWORD` | PostgreSQL |
| `REDIS_URL` | Sidekiq, cache, rate limits |
| `SECRET_KEY_BASE`, `RAILS_MASTER_KEY` | Rails secrets; JWT signing derives from `SECRET_KEY_BASE` |
| `CURRENCY_API_KEY` | exchange rates (currencyapi.com) |
| `OPENFIGI_API_KEY` | optional, ISIN lookup |
| `SEC_USER_AGENT` | optional, enables SEC EDGAR financials (a contact string) |
| `AI_PROVIDER`, `AI_MODEL`, `ANTHROPIC_API_KEY` / `DEEPSEEK_API_KEY` | the AI service |
| `SIDEKIQ_USERNAME`, `SIDEKIQ_PASSWORD` | `/sidekiq` UI login in production (locked when unset) |
| `ETF_SYNC_TOKEN` | operator token for `POST /api/v1/etfs/sync` (off when unset) |

## Tests

```bash
PARALLEL_WORKERS=1 bin/rails test
(cd services/analytical && ruff check . && python -m pytest)
(cd services/ai && ruff check . && python -m pytest)
npx tsc --noEmit -p tsconfig.json
```

## Project structure

```
app/
  controllers/api/v1/     REST API (portfolios, chat stream, demo, admin, …)
  services/               look-through engine, scenarios, risk assembly, market data, demo
  jobs/                   holdings sync, prices, cache warm-up, demo recording
  javascript/frontend/    React app: pages, portfolio components, landing page
services/
  analytical/             FastAPI: risk, projections, market data
  ai/                     FastAPI: LLM agent with tool use
db/                       schema, migrations, iShares fund list
lib/tasks/                rake tasks (ETF data, demo, users, maintenance)
docker-compose.yaml       production stack
```
