"""Assemble one stock's insights: valuation vs. own history, developments,
sector percentiles. Network sources are injected so tests run offline."""

from __future__ import annotations

from bisect import bisect_right
from dataclasses import asdict
from datetime import date

from ..enrichment.base import RateLimitedError
from ..financials.service import build_financials
from .peers import outliers, peer_percentiles
from .signals import developments
from .valuation_history import band_stats, multiples_history

HISTORY_YEARS = 11  # ten full years of monthly multiples + one year of warm-up


class YahooPrices:
    """Monthly closes (split-adjusted, not dividend-adjusted) and FX via yfinance."""

    def monthly(self, ticker: str, start: date) -> tuple[list[tuple[date, float]], str | None]:
        import yfinance as yf

        try:
            t = yf.Ticker(ticker)
            df = t.history(start=start.isoformat(), interval="1mo", auto_adjust=False)
            currency = (t.history_metadata or {}).get("currency")
        except yf.exceptions.YFRateLimitError as e:
            raise RateLimitedError(str(e)) from e
        if df is None or df.empty:
            return [], currency
        scale = 0.01 if currency == "GBp" else 1.0
        rows = [(idx.date(), float(c) * scale) for idx, c in df["Close"].dropna().items()]
        return rows, ("GBP" if currency == "GBp" else currency)

    def fx(self, base: str, quote: str, start: date):
        """date -> units of `quote` per 1 `base` (latest month at or before d)."""
        rows, _ = self.monthly(f"{base}{quote}=X", start)
        if not rows:
            return None
        dates = [d for d, _ in rows]

        def rate(d: date) -> float | None:
            i = bisect_right(dates, d) - 1
            return rows[max(i, 0)][1]

        return rate


def build_insights(
    ticker: str, name: str | None, *, profile_source, yahoo_fin, edgar, prices, repo
) -> dict:
    notes: list[str] = []
    live = None
    try:
        live = profile_source.fetch_profile(ticker)
    except RateLimitedError:
        notes.append("Yahoo is rate-limiting; current multiples may be missing")
    profile = (live or {}).get("profile") or {}
    fundamentals = (live or {}).get("fundamentals")
    if fundamentals is not None:
        try:
            repo.upsert_many({ticker: fundamentals})  # also records sector for peers
        except Exception as e:  # noqa: BLE001 — cache write is best-effort
            print(f"[insights] cache write failed for {ticker}: {e}")

    current = asdict(fundamentals) if fundamentals is not None else {}
    sector = profile.get("sector") or current.get("sector")
    industry = profile.get("industry") or current.get("industry")
    base = {
        "ticker": ticker,
        "name": profile.get("name") or name,
        "sector": sector,
        "industry": industry,
        "quote_type": profile.get("quote_type"),
    }

    if profile.get("quote_type") and profile["quote_type"] != "EQUITY":
        return {
            **base,
            "status": "not_applicable",
            "notes": ["Insights cover individual companies, not funds."],
        }

    fin = build_financials(ticker, name, "annual", HISTORY_YEARS, "auto", yahoo_fin, edgar)
    notes.extend(fin.get("notes") or [])
    periods = fin.get("periods") or []
    ratios = fin.get("ratios") or []

    valuation = _valuation(ticker, fin, profile, current, prices, notes) if periods else None
    signals = developments(periods, ratios, fin.get("earnings") or []) if periods else []

    peers = None
    if sector:
        try:
            rows = repo.peer_rows(sector)
            peers = peer_percentiles({"ticker": ticker, **current}, rows, industry)
            peers["sector"], peers["industry"] = sector, industry
            peers["outliers"] = outliers(peers)
        except Exception as e:  # noqa: BLE001 — DB down: no peer context
            print(f"[insights] peer lookup failed for {ticker}: {e}")

    if not periods and not current:
        return {**base, "status": "not_found", "notes": notes}
    return {
        **base,
        "status": "ok",
        "financials_source": fin.get("source"),
        "currency": fin.get("currency"),
        "valuation": valuation,
        "developments": signals,
        "peers": peers,
        "current": {k: v for k, v in current.items() if k not in ("ticker", "sector", "industry")},
        "notes": notes,
    }


def _valuation(ticker, fin, profile, current, prices, notes) -> dict | None:
    periods = fin["periods"]
    oldest = min(date.fromisoformat(p["period_end"]) for p in periods)
    try:
        series_prices, quote_ccy = prices.monthly(ticker, oldest)
    except RateLimitedError:
        notes.append("price history unavailable (rate-limited)")
        return None
    if not series_prices:
        return None
    if profile.get("price"):
        series_prices = series_prices[:-1] + [(date.today(), float(profile["price"]))]

    fx = None
    report_ccy = fin.get("currency")
    if report_ccy and quote_ccy and report_ccy != quote_ccy:
        fx = prices.fx(report_ccy, quote_ccy, oldest)
        if fx is None:
            notes.append(f"no {report_ccy}/{quote_ccy} rate; valuation history skipped")
            return None

    series = multiples_history(series_prices, periods, fx)
    if not series:
        return None

    # Sanity check against Yahoo's own trailing P/E: ADRs representing several
    # ordinary shares (or a broken split adjustment) show up as a big mismatch.
    ours, theirs = series[-1].get("pe"), current.get("trailing_pe")
    if ours and theirs and not 0.4 <= ours / theirs <= 2.5:
        notes.append(
            "rebuilt multiples disagree with Yahoo's current P/E "
            "(e.g. ADR share ratio); valuation history hidden"
        )
        return None

    return {
        "basis": "last reported fiscal year",
        "quote_currency": quote_ccy,
        "series": series,
        "stats": band_stats(series),
    }
