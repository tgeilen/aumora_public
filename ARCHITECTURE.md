# Aumora — Architecture Overview

**ETF Portfolio Management Platform**

*Document prepared for AWS Solution Architect application*

---

## Executive Summary

Aumora is a full-stack portfolio management application for tracking and analyzing Exchange Traded Fund (ETF) investments. The platform combines a modern Rails API backend with a React/TypeScript frontend, featuring automated ETF data synchronization, multi-currency support, and comprehensive portfolio analytics. The architecture emphasizes reliability, maintainability, and production readiness through containerization, background job processing, and security-first design.

---

## High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                              CLIENT LAYER                                     │
│  React 18 + TypeScript SPA (Vite) │ Bootstrap 5 │ Tailwind CSS │ Recharts    │
└─────────────────────────────────────────────────────────────────────────────┘
                                        │
                                        │ HTTPS / REST API
                                        ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                              API LAYER                                        │
│  Rails 8 API │ JWT Auth (Devise) │ JSON:API Serialization │ CORS            │
└─────────────────────────────────────────────────────────────────────────────┘
                                        │
                    ┌───────────────────┼───────────────────┐
                    ▼                   ▼                   ▼
┌──────────────────────┐  ┌──────────────────────┐  ┌──────────────────────┐
│   Web Process        │  │   Background Jobs     │  │   External Services   │
│   Puma + Thruster    │  │   Sidekiq + Redis    │  │   iShares, Currency   │
│   Port 80/3000       │  │   Cron (sidekiq-cron)│  │   API                 │
└──────────────────────┘  └──────────────────────┘  └──────────────────────┘
                    │                   │
                    └───────────────────┼───────────────────┘
                                        ▼
┌─────────────────────────────────────────────────────────────────────────────┐
│                              DATA LAYER                                       │
│  PostgreSQL │ Solid Cache │ Solid Queue │ Solid Cable                        │
└─────────────────────────────────────────────────────────────────────────────┘
```

---

## Technology Stack

### Backend
| Component | Technology | Purpose |
|-----------|------------|---------|
| Framework | Ruby on Rails 8.0.2 | API, business logic, ORM |
| Database | PostgreSQL | Primary data store with JSONB support |
| Authentication | Devise + devise-jwt | JWT-based stateless auth, email confirmation, password reset |
| Background Jobs | Sidekiq + sidekiq-cron | Async processing, scheduled ETF sync |
| Message Queue | Redis | Sidekiq job queue |
| HTTP Client | HTTParty | External API calls |
| File Parsing | Nokogiri, Creek, CSV | HTML, Excel (XLS), CSV parsing |
| Bulk Operations | activerecord-import | Efficient bulk inserts for ETF holdings |
| API Serialization | jsonapi-serializer | Consistent JSON:API responses |
| Web Server | Puma + Thruster | HTTP server with asset caching |

### Frontend
| Component | Technology | Purpose |
|-----------|------------|---------|
| Framework | React 18 + TypeScript | Type-safe SPA |
| Build | Vite | Fast dev server, optimized production builds |
| Routing | React Router v7 | Client-side routing |
| State/Data | TanStack Query | Server state, caching, optimistic updates |
| Styling | Bootstrap 5 + Tailwind CSS 4 | Responsive UI |
| Charts | Recharts | Portfolio visualization |
| HTTP | Axios | API client with interceptors |

### Infrastructure
| Component | Technology | Purpose |
|-----------|------------|---------|
| Containerization | Docker | Multi-stage production image |
| Deployment | Kamal | Container orchestration (Docker-based) |
| Cache | Solid Cache | Rails 8 database-backed cache |
| Job Queue (alt) | Solid Queue | Database-backed queue option |
| WebSockets | Solid Cable | Real-time (database-backed) |

---

## Project Structure

```
aumora/
├── app/
│   ├── controllers/api/v1/          # RESTful API (versioned)
│   │   ├── portfolios_controller
│   │   ├── sessions_controller
│   │   ├── users_controller
│   │   ├── etf_sync_controller
│   │   └── ...
│   ├── models/                      # ActiveRecord models
│   │   ├── user, portfolio, etf, asset
│   │   ├── portfolio_entry, portfolio_asset_entry
│   │   ├── etf_holding, exchange_rate
│   │   └── etf_provider
│   ├── services/                    # Business logic
│   │   ├── exchange_rate_service.rb
│   │   └── etf_data/
│   │       ├── fetchers/            # Provider-specific fetchers
│   │       │   ├── base_fetcher.rb
│   │       │   └── ishares_fetcher.rb
│   │       ├── parsers/             # Format-specific parsers
│   │       │   ├── base_parser.rb
│   │       │   ├── ishares_equity_parser.rb
│   │       │   └── ishares_bond_parser.rb
│   │       ├── importers/
│   │       │   └── ishares_etf_importer.rb
│   │       └── rate_limiter.rb
│   ├── jobs/                        # Sidekiq background jobs
│   │   ├── etf_sync_job.rb          # Batch orchestration
│   │   ├── etf_data_fetch_job.rb   # Per-ETF fetch
│   │   ├── scheduled_etf_sync_job.rb
│   │   └── keep_alive_job.rb
│   └── javascript/frontend/        # React SPA
│       ├── components/
│       ├── pages/
│       ├── hooks/
│       ├── services/                # API client layer
│       └── contexts/
├── config/
│   ├── routes.rb
│   ├── database.yml
│   ├── puma.rb
│   ├── schedule.yml                 # Sidekiq-cron jobs
│   └── initializers/
├── db/
│   ├── schema.rb
│   ├── migrate/
│   └── seed_data/                   # iShares ETF list (XLS)
├── lib/tasks/                       # Rake tasks
├── .github/workflows/ci.yml         # GitHub Actions CI
├── Dockerfile                       # Multi-stage production image
├── Procfile                         # Heroku/process manager
└── bin/docker-entrypoint            # Container startup
```

---

## Data Model & Schema

### Entity Relationship Overview

```
User ──┬──< Portfolio ──┬──< PortfolioEntry >── ETF
       │                │
       │                └──< PortfolioAssetEntry >── Asset
       │
ETF ───┴──< EtfHolding >── Asset
       │
       └── EtfProvider

ExchangeRate (standalone, currency → USD)
```

### Key Tables

| Table | Purpose |
|-------|---------|
| `users` | Auth (Devise), email confirmation, password reset |
| `portfolios` | User-owned portfolio containers |
| `portfolio_entries` | ETF holdings (shares, purchase price, date) |
| `portfolio_asset_entries` | Direct asset holdings |
| `etfs` | ETF metadata, provider, price, last sync |
| `assets` | Securities (stocks/bonds), industry, country, price |
| `etf_holdings` | ETF → Asset weights, date-based snapshots |
| `etf_providers` | Data source config (iShares, etc.) |
| `exchange_rates` | Currency → USD rates |
| `jwt_denylists` | Revoked JWT tokens |

### Design Decisions

- **Historical ETF holdings**: `etf_holdings` uses `as_of_date` for date-based snapshots; analysis always uses the latest date per ETF.
- **Asset normalization**: Unique `identifier` with normalization (exchange prefixes removed, ISIN handling) to avoid duplicates.
- **Multi-currency**: Assets store `price`, `price_currency`, and `price_usd`; `ExchangeRateService` fetches and stores rates.
- **JSONB metadata**: Flexible storage for provider-specific data on `assets` and `etfs`.

---

## Core Services & Flows

### 1. ETF Data Synchronization Pipeline

```
User/API/Cron → EtfSyncJob → EtfDataFetchJob (per ETF)
                    │
                    ├── RateLimiter (configurable per provider)
                    ├── HTTParty → iShares product page
                    ├── Parse HTML → find CSV/XLS download link
                    ├── Download file
                    ├── Parser (equity vs bond) → holdings data
                    └── etf.update_holdings_from_data (bulk import)
```

- **Rate limiting**: In-memory rate limiter with configurable windows, cooldown on 429.
- **Parsers**: `IsharesEquityParser` and `IsharesBondParser` extend `BaseParser`; handle CSV/XLS, multiple delimiters, language variants.
- **Bulk import**: `activerecord-import` for efficient `EtfHolding` inserts.

### 2. Portfolio Analysis Engine

The `Portfolio` model implements several analysis methods:

| Method | Output |
|--------|--------|
| `holdings_breakdown` | Combined ETF + direct asset exposure by stock, industry, country |
| `etf_holdings_breakdown` | ETF-only normalized breakdown |
| `asset_holdings_breakdown` | Direct asset-only normalized breakdown |
| `total_holdings_exposure` | Per-security exposure (direct + via ETFs) |

**Optimization**: Uses `includes`, `group_by`, and batched queries to avoid N+1 when aggregating ETF holdings across portfolios.

### 3. Exchange Rate Service

- **API**: Currency API (currencyapi.com) for USD conversion.
- **Caching**: Rates stored in `exchange_rates`; `ensure_updated_rates(max_age)` avoids redundant fetches.
- **Rake task**: `rails exchange_rates:fetch` for manual/scheduled updates.

---

## API Design

### Versioning & Conventions

- **Base path**: `/api/v1`
- **Format**: JSON:API via `jsonapi-serializer`
- **Auth**: JWT in `Authorization: Bearer <token>` header

### Key Endpoints

| Method | Path | Purpose |
|--------|------|---------|
| POST | `/api/v1/login` | Authenticate, return JWT |
| DELETE | `/api/v1/logout` | Revoke JWT |
| POST | `/api/v1/users` | Register |
| GET | `/api/v1/users/current` | Current user |
| GET/POST | `/api/v1/etfs/sync` | Trigger ETF sync |
| GET | `/api/v1/portfolios/:id/holdings_breakdown` | Combined breakdown |
| GET | `/api/v1/portfolios/:id/total_holdings_exposure` | Total exposure |

### Health & Operations

- `GET /up` — Health check (load balancer / uptime monitoring)
- `GET /sidekiq` — Sidekiq dashboard (Basic Auth in production)

---

## Security

- **Authentication**: JWT with devise-jwt; tokens stored in HTTP-only cookies or Authorization header.
- **Password**: Devise bcrypt; reset and confirmation flows.
- **CORS**: `rack-cors` for controlled cross-origin access.
- **Secrets**: `SECRET_KEY_BASE`, `CURRENCY_API_KEY`, DB credentials via env vars; `.env` not committed.
- **CI**: Brakeman (Rails), `importmap audit` (JS) in GitHub Actions.
- **Sidekiq**: Basic Auth in production via `SIDEKIQ_USERNAME` / `SIDEKIQ_PASSWORD`.

---

## Deployment & Infrastructure

### Containerization

- **Dockerfile**: Multi-stage build (Ruby 3.3.7-slim).
- **Stages**: base → build (gems, assets) → final (minimal runtime).
- **User**: Non-root (`rails:1000:1000`).
- **Entrypoint**: `bin/docker-entrypoint` runs `db:prepare` when starting the server.
- **Server**: Thruster (Puma) on port 80.

### Process Model

- **Procfile**: `web` (Puma), `worker` (Sidekiq), `release` (migrations + asset build).
- **Redis**: `REDIS_URL` for Sidekiq; supports `rediss://` with SSL params.

### Scheduled Jobs (sidekiq-cron)

| Job | Schedule | Purpose |
|-----|----------|---------|
| `KeepAliveJob` | */25 * * * * | Prevent dyno sleep (e.g. Heroku Eco) |
| `ScheduledEtfSyncJob` | 0 4 * * * | Daily ETF sync at 4 AM UTC |

### CI/CD (GitHub Actions)

- **Jobs**: `scan_ruby` (Brakeman), `scan_js` (importmap audit), `lint` (RuboCop), `test` (RSpec + system tests).
- **Test DB**: PostgreSQL service container.
- **Artifacts**: Screenshots from failed system tests.

### Deployment Targets

- **Kamal**: Referenced in Gemfile; deploy config excluded from repo (`.dockerignore`).
- **Heroku**: Procfile, Redis, release phase compatible.
- **Generic**: Docker image can run on any container platform (ECS, EKS, App Runner, etc.).

---

## AWS-Relevant Considerations

### Current Architecture → AWS Mapping

| Component | Current | AWS Equivalent |
|-----------|---------|----------------|
| Web/API | Puma in container | ECS Fargate, App Runner, or Elastic Beanstalk |
| Background jobs | Sidekiq + Redis | ElastiCache (Redis) + ECS worker tasks |
| Database | PostgreSQL | RDS PostgreSQL or Aurora |
| Object storage | (none) | S3 for seed data, exports, backups |
| Secrets | Env vars | Secrets Manager, Parameter Store |
| CDN | Thruster | CloudFront + S3/ALB |
| Monitoring | (basic) | CloudWatch, X-Ray |
| CI/CD | GitHub Actions | CodePipeline, or Actions → ECR/ECS |

### Scalability

- **Horizontal**: Stateless API; scale web and worker processes independently.
- **Database**: Connection pooling via `RAILS_MAX_THREADS`; read replicas possible for read-heavy analysis.
- **Jobs**: Sidekiq queues (`scheduled`, `etf_sync`, `etf_data`, `default`) allow priority and scaling of workers.

### Resilience

- **Rate limiting**: Protects external APIs; configurable per provider.
- **Retries**: Sidekiq retries failed jobs with backoff.
- **Health check**: `/up` for ALB/ECS health checks.

---

## Development Setup

### Prerequisites

- Ruby 3.3.7, PostgreSQL 9.3+, Node.js 18+

### Quick Start

```bash
bundle install && npm install
rails db:create db:migrate
# Configure .env (DATABASE_*, SECRET_KEY_BASE, CURRENCY_API_KEY, etc.)
rails server          # API on :3000
npm run dev           # Vite on :5173
bundle exec sidekiq   # Background jobs
```

### Rake Tasks

- `rails etf_data:import_ishares_etfs` — Import ETF list from XLS
- `rails etf_data:process_holdings_file[TICKER,FILE_PATH]` — Process local holdings file
- `rails exchange_rates:fetch` — Update exchange rates

---

## Summary

Aumora demonstrates a production-oriented full-stack architecture with clear separation of concerns, robust background processing, and security-aware design. The combination of Rails 8, React/TypeScript, Sidekiq, and Docker provides a solid foundation for deployment on AWS or other cloud platforms, with clear paths for scaling and operational improvements.
