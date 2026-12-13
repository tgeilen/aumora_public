"""Source selection + derived metrics for one company's financials."""

from __future__ import annotations

from ..enrichment.base import RateLimitedError
from .analysis import derive, summarize

MAX_EARNINGS_ROWS = 8


def build_financials(
    ticker: str, name: str | None, frequency: str, max_periods: int, source_pref: str, yahoo, edgar
) -> dict:
    """Annual: SEC EDGAR when enabled and the company files there (deeper,
    official), else Yahoo. Quarterly: Yahoo. `source_pref` forces one source."""
    result, notes = None, []

    want_sec = frequency == "annual" and source_pref in ("auto", "sec")
    if want_sec and edgar is not None and edgar.enabled:
        try:
            cik = edgar.match_cik(ticker, name)
            if cik:
                result = edgar.fetch(cik, max_periods)
                if result:
                    result["sec_cik"] = cik
                if result and len(result["periods"]) < 2:
                    result = None  # too thin to beat Yahoo
        except Exception as e:  # noqa: BLE001 — SEC down/throttled: fall back
            notes.append(f"SEC EDGAR unavailable ({type(e).__name__}); used Yahoo")
            result = None
    elif source_pref == "sec" and frequency == "quarterly":
        notes.append("SEC data is annual only; used Yahoo for quarterly")
    elif source_pref == "sec":
        notes.append("SEC EDGAR is not configured (SEC_USER_AGENT); used Yahoo")

    rate_limited = False
    if result is None:
        if source_pref == "sec" and not notes:
            notes.append("company not found in SEC EDGAR; used Yahoo")
        try:
            result = yahoo.fetch(ticker, frequency, max_periods)
        except RateLimitedError:
            rate_limited = True

    if not result:
        return {
            "status": "not_found",
            "ticker": ticker,
            "rate_limited": rate_limited,
            "notes": notes,
        }

    # SEC filings carry no analyst estimates: add Yahoo's EPS surprise history.
    if result["source"] == "sec" and not result.get("earnings"):
        try:
            result["earnings"] = yahoo.earnings(ticker)
        except Exception:  # noqa: BLE001 — garnish only
            pass

    if result.get("split_adjusted"):
        notes.append("older per-share figures (EPS, shares) rescaled for stock splits")

    periods = result["periods"]
    return {
        "status": "ok",
        "ticker": ticker,
        "source": result["source"],
        "sec_cik": result.get("sec_cik"),
        "name": result.get("name"),
        "currency": result.get("currency"),
        "frequency": frequency,
        "periods": periods,
        "ratios": derive(periods, frequency),
        "summary": summarize(periods, frequency),
        "earnings": (result.get("earnings") or [])[:MAX_EARNINGS_ROWS],
        "notes": notes,
    }
