"""Aumora Analytical Service (FastAPI).

Stateless compute over a Portfolio Snapshot. The Rails Core posts the
look-through securities; this service enriches them (Yahoo) and returns computed
metrics. It owns no portfolio math beyond aggregation — the engine computes,
this layer measures. (ROADMAP.md M2.)
"""

import os
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict
from datetime import UTC, datetime
from typing import Annotated

from fastapi import Depends, FastAPI

from .db import fundamentals_repo as repo
from .enrichment.base import EnrichmentSource, RateLimitedError
from .enrichment.db_backed import DatabaseBackedAdapter
from .enrichment.yahoo import YahooAdapter
from .financials.edgar import EdgarFinancials
from .financials.service import build_financials
from .financials.yahoo import YahooFinancials
from .insights.service import YahooPrices, build_insights
from .metrics.projection import project
from .metrics.risk import compute_risk
from .metrics.valuation import compute_blended_valuation
from .schemas import (
    FinancialsRequest,
    InsightsRequest,
    InstrumentFundamentalsBatchRequest,
    InstrumentFundamentalsRequest,
    NameResolutionRequest,
    NameResolutionResponse,
    ProjectionRequest,
    RefreshRequest,
    RefreshResponse,
    RiskRequest,
    RiskResponse,
    ValuationRequest,
    ValuationResponse,
)

app = FastAPI(title="Aumora Analytical Service", version="0.1.0")

# Valuation path: fast, bounded at max_holdings securities per call.
_yahoo = YahooAdapter(max_workers=12, fetch_deadline_seconds=20.0)

# Refresh path: gentle — fewer concurrent workers to avoid rate limiting when
# processing hundreds of tickers across multiple passes.
_yahoo_refresh = YahooAdapter(max_workers=4, fetch_deadline_seconds=30.0)


def get_enrichment_source() -> EnrichmentSource:
    return DatabaseBackedAdapter(yahoo=_yahoo)


def get_profile_source() -> YahooAdapter:
    return _yahoo


# Financials: Yahoo statements + SEC EDGAR (enabled only when SEC_USER_AGENT is
# set; Coolify injects unset pass-throughs as "", which counts as unset).
_yahoo_financials = YahooFinancials()
_edgar = EdgarFinancials(os.getenv("SEC_USER_AGENT", "").strip() or None)


_prices = YahooPrices()


def get_price_source() -> YahooPrices:
    return _prices


def get_financials_sources() -> tuple:
    return _yahoo_financials, _edgar


@app.get("/health")
def health() -> dict:
    return {"status": "ok"}


@app.get("/")
def root() -> dict:
    return {
        "service": "aumora-analytical",
        "version": "0.1.0",
        "endpoints": [
            "/health",
            "/metrics/valuation",
            "/metrics/risk",
            "/enrichment/refresh",
            "/enrichment/resolve_names",
            "/enrichment/instrument",
            "/enrichment/instruments",
            "/financials",
        ],
    }


@app.post("/metrics/valuation", response_model=ValuationResponse)
def valuation(
    request: ValuationRequest,
    source: Annotated[EnrichmentSource, Depends(get_enrichment_source)],
) -> dict:
    return compute_blended_valuation(
        request.securities,
        source,
        min_weight=request.min_weight,
        max_holdings=request.max_holdings,
    )


@app.post("/metrics/risk", response_model=RiskResponse)
def risk(request: RiskRequest) -> dict:
    """Returns-based risk over the current-weights portfolio (RiskRequest docs).

    Stateless: Rails assembles the price series; this endpoint only computes.
    """
    return compute_risk(
        request.positions,
        request.benchmark_series,
        benchmark_name=request.benchmark_name,
        risk_free_rate=request.risk_free_rate,
        windows=request.windows,
    )


@app.post("/metrics/projection")
def projection(request: ProjectionRequest) -> dict:
    """Monte Carlo wealth projection. Rails supplies the value, expected return,
    volatility, horizon, optional contribution, and goal; this only simulates."""
    return project(
        value=request.value,
        expected_return=request.expected_return,
        volatility=request.volatility,
        years=request.years,
        monthly_contribution=request.monthly_contribution,
        goal=request.goal,
        n_sims=request.n_sims,
        seed=request.seed,
    )


@app.post("/enrichment/instrument")
def instrument_fundamentals(
    request: InstrumentFundamentalsRequest,
    source: Annotated[YahooAdapter, Depends(get_profile_source)],
) -> dict:
    """Current fundamentals (P/E, P/B, yield, margins…) + quote context for ONE
    stock or ETF — the agent's single-instrument lookup.

    Live from Yahoo so the agent quotes today's multiples; a successful fetch
    also refreshes the shared cache. If Yahoo is rate-limited or empty, falls
    back to the cached row and says how old it is (`as_of`, `source: cache`).
    """
    return _instrument_lookup(request, source)


@app.post("/insights")
def insights(
    request: InsightsRequest,
    profile_source: Annotated[YahooAdapter, Depends(get_profile_source)],
    sources: Annotated[tuple, Depends(get_financials_sources)],
    prices: Annotated[YahooPrices, Depends(get_price_source)],
) -> dict:
    """Valuation vs. the stock's own history, rule-based developments and sector
    percentiles for 1-5 stocks (parallel; results keep the request order)."""
    yahoo, edgar = sources

    def one(item: InstrumentFundamentalsRequest) -> dict:
        from .enrichment.resolver import resolve_yahoo_ticker

        ticker = (item.yahoo_ticker or "").strip() or resolve_yahoo_ticker(
            item.identifier, item.security_type
        )
        if not ticker:
            return {"status": "unresolved", "identifier": item.identifier}
        try:
            return build_insights(ticker, item.name, profile_source=profile_source,
                                  yahoo_fin=yahoo, edgar=edgar, prices=prices, repo=repo)
        except Exception as e:  # noqa: BLE001 — one bad ticker never fails the batch
            print(f"[insights] {ticker}: {type(e).__name__}: {e}")
            return {"status": "error", "ticker": ticker}

    with ThreadPoolExecutor(max_workers=min(5, max(1, len(request.instruments)))) as pool:
        return {"results": list(pool.map(one, request.instruments))}


@app.post("/enrichment/instruments")
def instruments_fundamentals(
    request: InstrumentFundamentalsBatchRequest,
    source: Annotated[YahooAdapter, Depends(get_profile_source)],
) -> dict:
    """Batch of /enrichment/instrument lookups (stock comparison), fetched in
    parallel; results keep the request order."""
    with ThreadPoolExecutor(max_workers=min(5, max(1, len(request.instruments)))) as pool:
        results = list(pool.map(lambda r: _instrument_lookup(r, source), request.instruments))
    return {"results": results}


@app.post("/financials")
def financials(
    request: FinancialsRequest,
    sources: Annotated[tuple, Depends(get_financials_sources)],
) -> dict:
    """Normalized income statement, balance sheet and cash flow for one company,
    with engine-computed margins, growth and CAGRs. Annual from SEC EDGAR when
    available (10+ years, official), else Yahoo; quarterly from Yahoo."""
    from .enrichment.resolver import resolve_yahoo_ticker

    ticker = (request.yahoo_ticker or "").strip() or resolve_yahoo_ticker(
        request.identifier, request.security_type
    )
    if not ticker:
        return {"status": "unresolved", "identifier": request.identifier}
    yahoo, edgar = sources
    return build_financials(ticker, request.name, request.frequency, request.periods,
                            request.source, yahoo, edgar)


def _instrument_lookup(request: InstrumentFundamentalsRequest, source) -> dict:
    from .enrichment.resolver import resolve_yahoo_ticker

    ticker = (request.yahoo_ticker or "").strip() or resolve_yahoo_ticker(
        request.identifier, request.security_type
    )
    if not ticker:
        return {"status": "unresolved", "identifier": request.identifier}

    live, rate_limited = None, False
    try:
        live = source.fetch_profile(ticker)
    except RateLimitedError:
        rate_limited = True

    if live:
        fundamentals = live.get("fundamentals")
        if fundamentals:
            try:
                repo.upsert_many({ticker: fundamentals})
            except Exception as e:  # noqa: BLE001 — cache write is best-effort
                print(f"[instrument] cache write failed for {ticker}: {e}")
        return {
            "status": "ok",
            "ticker": ticker,
            "source": "live",
            "as_of": datetime.now(UTC).isoformat(),
            "fundamentals": _fundamentals_dict(fundamentals),
            "profile": live.get("profile") or {},
        }

    try:
        cached = repo.get_one_with_timestamp(ticker)
    except Exception as e:  # noqa: BLE001 — DB down: report no data honestly
        print(f"[instrument] cache read failed for {ticker}: {e}")
        cached = None
    if cached:
        fundamentals, fetched_at = cached
        return {
            "status": "ok",
            "ticker": ticker,
            "source": "cache",
            "as_of": fetched_at.isoformat() if fetched_at else None,
            "fundamentals": _fundamentals_dict(fundamentals),
            "profile": {},
        }

    return {"status": "not_found", "ticker": ticker, "rate_limited": rate_limited}


def _fundamentals_dict(fundamentals) -> dict:
    if not fundamentals:
        return {}
    data = asdict(fundamentals)
    for label in ("ticker", "sector", "industry"):  # labels live in the profile
        data.pop(label, None)
    return data


@app.post("/enrichment/refresh", response_model=RefreshResponse)
def refresh_fundamentals(request: RefreshRequest) -> dict:
    """Fetch fundamentals from Yahoo with multiple retry passes and persist to DB.

    Accepts the same securities payload as /metrics/valuation. Resolves equity
    tickers, then runs up to `passes` rounds re-attempting only the tickers that
    returned no data in the previous round. Yahoo is non-deterministic at the
    margin, so retrying meaningfully improves coverage.
    """
    from .enrichment.resolver import resolve_yahoo_ticker

    tickers: list[str] = sorted({
        t
        for s in request.securities
        if (s.security_type or "equity").lower() == "equity"
        if (t := resolve_yahoo_ticker(s.identifier, s.security_type))
    })

    # Conservative settings: small batches + delays keep Yahoo from rate-limiting
    # even on a fresh IP. Total time for 969 tickers, 3 passes ≈ 10–15 min.
    BATCH = 25       # tickers per chunk
    BATCH_DELAY = 4  # seconds between chunks within a pass
    PASS_DELAY = 15  # seconds between retry passes

    remaining = set(tickers)
    all_resolved: dict = {}
    passes_run = 0
    rate_limited = False

    for i in range(request.passes):
        if not remaining:
            break
        if i > 0:
            print(
                f"[refresh] pass {i} done, {len(remaining)} unresolved — "
                f"waiting {PASS_DELAY}s before retry"
            )
            time.sleep(PASS_DELAY)
        batch_list = sorted(remaining)
        for j in range(0, len(batch_list), BATCH):
            chunk = batch_list[j : j + BATCH]
            try:
                results = _yahoo_refresh.fetch(chunk)
            except RateLimitedError:
                print(f"[refresh] rate-limited after {len(all_resolved)} resolved — stopping early")
                rate_limited = True
                break
            all_resolved.update(results)
            remaining -= set(results.keys())
            print(
                f"[refresh] pass {i+1}, batch {j//BATCH + 1}: "
                f"{len(results)}/{len(chunk)} resolved, {len(remaining)} remaining total"
            )
            if j + BATCH < len(batch_list):
                time.sleep(BATCH_DELAY)
        passes_run += 1
        if rate_limited:
            break

    if all_resolved:
        repo.upsert_many(all_resolved)

    # Cache unresolved tickers as not_found so the valuation path skips them
    # (they'll be retried after the NOT_FOUND_TTL_DAYS window expires)
    if remaining and not rate_limited:
        repo.upsert_not_found(sorted(remaining))
        print(f"[refresh] cached {len(remaining)} not-found tickers")

    return {
        "resolved": len(all_resolved),
        "tickers_attempted": len(tickers),
        "unresolved_sample": sorted(remaining)[:20],
        "passes_run": passes_run,
    }


@app.post("/enrichment/resolve_names", response_model=NameResolutionResponse)
def resolve_names(request: NameResolutionRequest) -> dict:
    """Resolve unrecognised asset identifiers to Yahoo tickers via name search.

    For each asset, queries Yahoo Finance Search by name, scores candidates by
    string similarity (+ country/exchange hints), and persists the mapping to
    asset_identifier_mappings. Subsequent enrichment calls use the DB mapping
    instead of falling back to the raw identifier.

    ISIN is extracted best-effort from the matched ticker.
    """
    from .db import identifier_mappings_repo as id_repo
    from .enrichment.name_resolver import resolve_by_name

    equities = [
        a for a in request.assets
        if (a.security_type or "equity").lower() == "equity" and a.name
    ]

    # Skip identifiers already mapped (unless caller opts out)
    if request.skip_existing:
        existing = id_repo.get_many([a.identifier for a in equities])
        to_resolve = [a for a in equities if a.identifier not in existing]
        skipped = len(equities) - len(to_resolve)
    else:
        to_resolve = equities
        skipped = 0

    results = []
    failed = 0

    for i, asset in enumerate(to_resolve):
        mapping = resolve_by_name(
            identifier=asset.identifier,
            name=asset.name,
            country=asset.country,
            min_score=request.min_score,
        )
        if mapping:
            results.append(mapping)
        else:
            failed += 1

        # Batch delay — flush to DB and pause every batch_size assets
        if (i + 1) % request.batch_size == 0:
            if results:
                id_repo.upsert_many(results[-request.batch_size:])
            print(f"[resolve_names] {i+1}/{len(to_resolve)} — {len(results)} resolved so far")
            time.sleep(request.batch_delay)

    # Persist any remaining
    remainder = len(results) % request.batch_size or len(results)
    if remainder:
        id_repo.upsert_many(results[-remainder:])

    print(f"[resolve_names] done: {len(results)} resolved, {failed} failed, {skipped} skipped")

    return {
        "resolved": len(results),
        "skipped": skipped,
        "failed": failed,
        "results": results,
    }
