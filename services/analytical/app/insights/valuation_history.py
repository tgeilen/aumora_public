"""Valuation multiples over time from annual financials + monthly prices.

Yahoo has no P/E history, so we rebuild it: at each month-end the price is
divided by the figures of the latest fiscal year that had been *reported* by then
(period end + a reporting lag, so we never use numbers the market hadn't seen).
Annual-based ("last fiscal year") multiples, not TTM — fine for a 5-10 year band.
"""

from __future__ import annotations

from bisect import bisect_right
from collections.abc import Callable
from datetime import date, timedelta
from statistics import median

REPORT_LAG_DAYS = 75  # 10-K deadline is 60-90 days after year end
MAX_MEANINGFUL_PE = 300.0  # near-zero earnings make P/E noise, not signal
MIN_POINTS = 24  # two years of months before a band means anything
METRICS = ("pe", "ps", "pfcf")


def multiples_history(
    prices: list[tuple[date, float]],
    periods: list[dict],
    fx: Callable[[date], float | None] | None = None,
    report_lag_days: int = REPORT_LAG_DAYS,
) -> list[dict]:
    """Monthly {date, pe, ps, pfcf}. `prices` oldest-first in the quote currency;
    `periods` annual, newest-first (as build_financials returns them); `fx(d)`
    converts one unit of the reporting currency into the quote currency."""
    known = sorted(
        (date.fromisoformat(p["period_end"]) + timedelta(days=report_lag_days), p)
        for p in periods
        if p.get("period_end")
    )
    if not known:
        return []
    available = [k[0] for k in known]

    out = []
    for d, price in prices:
        i = bisect_right(available, d) - 1
        if i < 0 or not price or price <= 0:
            continue
        p = known[i][1]
        rate = 1.0 if fx is None else fx(d)
        if not rate:
            continue
        eps = _scaled(p.get("diluted_eps"), rate)
        shares = p.get("diluted_shares")
        revenue = _scaled(p.get("revenue"), rate)
        fcf = _scaled(p.get("free_cash_flow"), rate)
        cap = price * shares if shares else None

        pe = price / eps if eps and eps > 0 else None
        out.append(
            {
                "date": d.isoformat(),
                "fiscal_year_end": p["period_end"],
                "pe": round(pe, 2) if pe and pe <= MAX_MEANINGFUL_PE else None,
                "ps": round(cap / revenue, 3) if cap and revenue and revenue > 0 else None,
                "pfcf": round(cap / fcf, 2) if cap and fcf and fcf > 0 else None,
            }
        )
    return out


def band_stats(series: list[dict]) -> dict:
    """Per metric: current value and where it sits in its own history."""
    stats = {}
    for m in METRICS:
        values = [p[m] for p in series if p.get(m) is not None]
        if len(values) < MIN_POINTS or series[-1].get(m) is None:
            continue
        current = series[-1][m]
        ordered = sorted(values)
        stats[m] = {
            "current": current,
            "median": round(median(ordered), 3),
            "p25": round(_quantile(ordered, 0.25), 3),
            "p75": round(_quantile(ordered, 0.75), 3),
            "min": ordered[0],
            "max": ordered[-1],
            # Share of months that were cheaper-or-equal: 0.9 = pricier than 90% of history.
            "percentile": round(sum(v <= current for v in ordered) / len(ordered), 3),
            "vs_median": round(current / median(ordered) - 1, 3),
            "months": len(values),
        }
    return stats


def _scaled(value, rate: float):
    return value * rate if value is not None else None


def _quantile(ordered: list[float], q: float) -> float:
    if len(ordered) == 1:
        return ordered[0]
    pos = (len(ordered) - 1) * q
    lo = int(pos)
    hi = min(lo + 1, len(ordered) - 1)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (pos - lo)
