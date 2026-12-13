"""Derived metrics over normalized periods (newest first): margins, growth, CAGR."""

from __future__ import annotations

from datetime import date


def _ratio(num, den) -> float | None:
    if num is None or den in (None, 0):
        return None
    return round(num / den, 6)


def _growth(curr, prev) -> float | None:
    # Growth off a negative or zero base is not meaningful (e.g. loss -> profit).
    if curr is None or prev is None or prev <= 0:
        return None
    return round(curr / prev - 1, 6)


def derive(periods: list[dict], frequency: str) -> list[dict]:
    """Per-period ratios. Growth is year over year: the prior period for annual
    data, four periods back for quarterly (so seasonality cancels)."""
    lag = 1 if frequency == "annual" else 4
    out = []
    for i, p in enumerate(periods):
        prev = periods[i + lag] if i + lag < len(periods) else {}
        out.append(
            {
                "period_end": p["period_end"],
                "gross_margin": _ratio(p.get("gross_profit"), p.get("revenue")),
                "operating_margin": _ratio(p.get("operating_income"), p.get("revenue")),
                "net_margin": _ratio(p.get("net_income"), p.get("revenue")),
                "fcf_margin": _ratio(p.get("free_cash_flow"), p.get("revenue")),
                "rd_intensity": _ratio(p.get("research_development"), p.get("revenue")),
                # ROE on period-end equity, annual only (a quarter's income would understate it).
                "return_on_equity": _ratio(p.get("net_income"), p.get("total_equity"))
                if frequency == "annual" and (p.get("total_equity") or 0) > 0
                else None,
                "debt_to_equity": _ratio(p.get("total_debt"), p.get("total_equity"))
                if (p.get("total_equity") or 0) > 0
                else None,
                "revenue_growth": _growth(p.get("revenue"), prev.get("revenue")),
                "net_income_growth": _growth(p.get("net_income"), prev.get("net_income")),
                "eps_growth": _growth(p.get("diluted_eps"), prev.get("diluted_eps")),
                "fcf_growth": _growth(p.get("free_cash_flow"), prev.get("free_cash_flow")),
            }
        )
    return out


def summarize(periods: list[dict], frequency: str) -> dict:
    """Multi-year CAGRs between the oldest and newest annual period."""
    if frequency != "annual" or len(periods) < 2:
        return {}
    newest, oldest = periods[0], periods[-1]
    # Span from the dates, not the row count: a missing filing year must not
    # inflate the CAGR.
    days = (
        date.fromisoformat(newest["period_end"]) - date.fromisoformat(oldest["period_end"])
    ).days
    years = round(days / 365.25)
    if years < 1:
        return {}

    def cagr(key):
        a, b = oldest.get(key), newest.get(key)
        if a is None or b is None or a <= 0 or b <= 0:
            return None
        return round((b / a) ** (1 / years) - 1, 6)

    return {
        "years_covered": years,
        "from_period": oldest["period_end"],
        "to_period": newest["period_end"],
        "revenue_cagr": cagr("revenue"),
        "net_income_cagr": cagr("net_income"),
        "eps_cagr": cagr("diluted_eps"),
        "fcf_cagr": cagr("free_cash_flow"),
    }
