# Aumora Analytical Service

Stateless Python/FastAPI service that computes look-through portfolio metrics.
Part of the monorepo (ROADMAP.md M2); deployed by Coolify as one `docker-compose.yaml`
service block on the internal `coolify` network. Core (Rails) posts the snapshot's
look-through securities; this service enriches them and returns computed metrics.

**Design:** the engine computes, this layer measures. Enrichment sources sit behind a
swappable adapter (`app/enrichment/`) — Yahoo Finance now, FMP/EODHD/academic later
(ARCHITECTURE_TARGET.md §6.4).

## Endpoints
- `GET /health` — liveness (used by the container healthcheck)
- `GET /` — service info
- `POST /metrics/valuation` — blended look-through valuation (P/E, P/B, dividend yield)
  with honest per-metric coverage. Aggregation: portfolio P/E is the weighted *harmonic*
  mean of constituent P/Es (not arithmetic); dividend yield is the weighted arithmetic mean.

## Develop
```bash
cd services/analytical
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt          # runtime (incl. yfinance)
pip install -r requirements-test.txt     # test/lint only (no yfinance)

ruff check . && python -m pytest         # lint + tests (offline, stubbed Yahoo)
uvicorn app.main:app --reload            # run locally on :8000
```

## Notes
- `yfinance` is lazy-imported inside the Yahoo adapter, so tests and CI run without it.
- Identifiers are resolved to Yahoo tickers in `app/enrichment/resolver.py` — first pass
  targets the resolvable equity subset (clean tickers); coverage is always reported.
