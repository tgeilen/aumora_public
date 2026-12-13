"""Yahoo (yfinance) statements -> normalized periods. Global coverage, short
history (~4 fiscal years, ~5 quarters). yfinance is imported lazily."""

from __future__ import annotations

import math

from ..enrichment.base import RateLimitedError
from .items import ALL_ITEMS, finalize_period

# Normalized item -> Yahoo row labels, first present wins.
YAHOO_ROWS: dict[str, tuple[str, ...]] = {
    "revenue": ("Total Revenue", "Operating Revenue"),
    "gross_profit": ("Gross Profit",),
    "operating_income": ("Operating Income", "Total Operating Income As Reported"),
    "net_income": ("Net Income Common Stockholders", "Net Income"),
    "ebitda": ("EBITDA", "Normalized EBITDA"),
    "research_development": ("Research And Development",),
    "diluted_eps": ("Diluted EPS",),
    "diluted_shares": ("Diluted Average Shares",),
    "operating_cash_flow": (
        "Operating Cash Flow",
        "Cash Flow From Continuing Operating Activities",
    ),
    "capex": ("Capital Expenditure",),
    "free_cash_flow": ("Free Cash Flow",),
    "dividends_paid": ("Cash Dividends Paid", "Common Stock Dividend Paid"),
    "share_buybacks": ("Repurchase Of Capital Stock", "Common Stock Payments"),
    "total_assets": ("Total Assets",),
    "total_liabilities": ("Total Liabilities Net Minority Interest",),
    "total_equity": ("Stockholders Equity", "Common Stock Equity"),
    "cash": ("Cash And Cash Equivalents", "Cash Cash Equivalents And Short Term Investments"),
    "total_debt": ("Total Debt",),
}

_FRAMES = {
    "annual": ("income_stmt", "cashflow", "balance_sheet"),
    "quarterly": ("quarterly_income_stmt", "quarterly_cashflow", "quarterly_balance_sheet"),
}


def _num(value) -> float | None:
    try:
        value = float(value)
    except (TypeError, ValueError):
        return None
    return None if math.isnan(value) or math.isinf(value) else value


def periods_from_frames(frames: list, max_periods: int) -> list[dict]:
    """Merge statement DataFrames (rows = labels, columns = period-end dates)
    into normalized period dicts, newest first. Periods without revenue or net
    income (Yahoo pads with empty columns) are dropped."""
    by_date: dict[str, dict] = {}
    for df in frames:
        if df is None or getattr(df, "empty", True):
            continue
        for col in df.columns:
            date = str(col.date()) if hasattr(col, "date") else str(col)[:10]
            row = by_date.setdefault(date, {"period_end": date})
            for item, labels in YAHOO_ROWS.items():
                if row.get(item) is not None:
                    continue
                for label in labels:
                    if label in df.index:
                        value = _num(df.at[label, col])
                        if value is not None:
                            row[item] = value
                            break

    periods = [
        finalize_period({"period_end": d, **{k: r.get(k) for k in ALL_ITEMS}})
        for d, r in by_date.items()
        if r.get("revenue") is not None or r.get("net_income") is not None
    ]
    periods.sort(key=lambda p: p["period_end"], reverse=True)
    return periods[:max_periods]


def earnings_from_frame(df) -> list[dict]:
    """yfinance earnings_history (index = quarter end) -> newest-first rows."""
    if df is None or getattr(df, "empty", True):
        return []
    rows = []
    for idx, r in df.iterrows():
        rows.append(
            {
                "quarter": str(idx.date()) if hasattr(idx, "date") else str(idx)[:10],
                "eps_actual": _num(r.get("epsActual")),
                "eps_estimate": _num(r.get("epsEstimate")),
                "surprise_pct": _num(r.get("surprisePercent")),
            }
        )
    rows.sort(key=lambda r: r["quarter"], reverse=True)
    return rows


class YahooFinancials:
    name = "yahoo"

    def fetch(self, ticker: str, frequency: str, max_periods: int) -> dict | None:
        import yfinance as yf

        try:
            t = yf.Ticker(ticker)
            frames = [getattr(t, attr) for attr in _FRAMES[frequency]]
        except yf.exceptions.YFRateLimitError as e:
            raise RateLimitedError(str(e)) from e
        except Exception:  # noqa: BLE001 — unknown ticker / Yahoo hiccup
            return None

        periods = periods_from_frames(frames, max_periods)
        if not periods:
            return None

        currency, name, earnings = None, None, []
        try:
            info = t.info or {}
            currency = info.get("financialCurrency") or info.get("currency")
            name = info.get("longName") or info.get("shortName")
        except Exception:  # noqa: BLE001 — statements are the point; info is garnish
            pass
        try:
            earnings = earnings_from_frame(t.earnings_history)
        except Exception:  # noqa: BLE001
            pass

        return {
            "source": "yahoo",
            "name": name,
            "currency": currency,
            "periods": periods,
            "earnings": earnings,
        }

    def earnings(self, ticker: str) -> list[dict]:
        import yfinance as yf

        return earnings_from_frame(yf.Ticker(ticker).earnings_history)
