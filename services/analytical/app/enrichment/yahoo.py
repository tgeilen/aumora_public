"""Yahoo Finance enrichment adapter.

Wraps yfinance to fetch per-security fundamentals. yfinance is imported lazily
inside the fetch path so that importing this module (and running the test suite
with a stub source) needs neither yfinance nor a network connection.

Caching is handled by the DB-backed layer (DatabaseBackedAdapter) — this class
is a pure live fetcher with no local state.
"""

from concurrent.futures import ThreadPoolExecutor, wait

from .base import Fundamentals, RateLimitedError


class YahooAdapter:
    name = "yahoo_finance"

    def __init__(self, max_workers: int = 12, fetch_deadline_seconds: float = 20.0):
        self._max_workers = max_workers
        self._fetch_deadline = fetch_deadline_seconds

    def fetch(self, tickers: list[str]) -> dict[str, Fundamentals]:
        return self._fetch_from_yahoo(tickers)

    def fetch_profile(self, ticker: str) -> dict | None:
        """Live fundamentals + quote context for ONE ticker (the agent's
        single-instrument lookup). Returns {"fundamentals": Fundamentals | None,
        "profile": {...}} or None when Yahoo has nothing for the ticker."""
        import yfinance as yf  # lazy, as above

        try:
            info = yf.Ticker(ticker).info or {}
        except yf.exceptions.YFRateLimitError as e:
            raise RateLimitedError(str(e)) from e
        except Exception:  # noqa: BLE001
            return None

        fundamentals = fundamentals_from_info(ticker, info)
        profile = profile_from_info(info)
        if fundamentals is None and profile.get("price") is None:
            return None
        return {"fundamentals": fundamentals, "profile": profile}

    def _fetch_from_yahoo(self, tickers: list[str]) -> dict[str, Fundamentals]:
        if not tickers:
            return {}

        import yfinance as yf  # lazy: keeps tests/import free of yfinance + network

        def fetch_one(ticker: str) -> tuple[str, Fundamentals | None]:
            try:
                info = yf.Ticker(ticker).info or {}
            except yf.exceptions.YFRateLimitError as e:
                raise RateLimitedError(str(e)) from e
            except Exception:  # noqa: BLE001 — never let one bad ticker fail the batch
                return ticker, None

            return ticker, fundamentals_from_info(ticker, info)

        # Fetch in parallel (yfinance releases the GIL on network I/O) and bound
        # total time, so one slow/hanging ticker can't stall the whole request.
        out: dict[str, Fundamentals] = {}
        with ThreadPoolExecutor(max_workers=min(self._max_workers, len(tickers))) as pool:
            futures = [pool.submit(fetch_one, t) for t in tickers]
            done, not_done = wait(futures, timeout=self._fetch_deadline)
            print(f"[yahoo] {len(done)} done, {len(not_done)} timed-out of {len(tickers)} tickers")
            for future in done:
                try:
                    ticker, fundamentals = future.result()
                except RateLimitedError:
                    raise  # surface to caller as our own type
                except Exception as e:  # noqa: BLE001
                    print(f"[yahoo] fetch_one error: {type(e).__name__}: {e}")
                    continue
                if fundamentals:
                    out[ticker] = fundamentals
            for future in not_done:
                future.cancel()
        print(f"[yahoo] resolved {len(out)} of {len(tickers)}")
        return out


def fundamentals_from_info(ticker: str, info: dict) -> Fundamentals | None:
    """Normalize a yfinance `.info` dict into Fundamentals; None if nothing usable."""
    values = {
        "trailing_pe": _positive(info.get("trailingPE")),
        "forward_pe": _positive(info.get("forwardPE")),
        "price_to_book": _positive(info.get("priceToBook")),
        "peg_ratio": _positive(info.get("pegRatio") or info.get("trailingPegRatio")),
        "ev_to_ebitda": _positive(info.get("enterpriseToEbitda")),
        "dividend_yield": _normalize_yield(info.get("dividendYield")),
        "return_on_equity": _signed_fraction(info.get("returnOnEquity")),
        "profit_margin": _signed_fraction(info.get("profitMargins")),
        "debt_to_equity": _normalize_debt_to_equity(info.get("debtToEquity")),
        "market_cap": _positive(info.get("marketCap")),
        "revenue_growth": _signed_fraction(info.get("revenueGrowth")),
        "operating_margin": _signed_fraction(info.get("operatingMargins")),
    }
    if all(v is None for v in values.values()):
        return None  # nothing usable — treat as unresolved
    return Fundamentals(
        ticker=ticker,
        sector=info.get("sector") or None,
        industry=info.get("industry") or None,
        **values,
    )


def profile_from_info(info: dict) -> dict:
    """Quote context for a single-instrument lookup (not persisted): price level,
    52-week range, beta, EPS, growth. Ratios stay in Fundamentals."""
    currency = info.get("currency")
    price = _positive(info.get("currentPrice") or info.get("regularMarketPrice"))
    high = _positive(info.get("fiftyTwoWeekHigh"))
    low = _positive(info.get("fiftyTwoWeekLow"))
    if currency == "GBp":  # London quotes in pence
        currency = "GBP"
        price, high, low = (v / 100.0 if v else v for v in (price, high, low))
    return {
        "name": info.get("longName") or info.get("shortName"),
        "quote_type": info.get("quoteType"),
        "exchange": info.get("exchange"),
        "currency": currency,
        "sector": info.get("sector"),
        "industry": info.get("industry"),
        "price": price,
        "fifty_two_week_high": high,
        "fifty_two_week_low": low,
        "beta": _signed_fraction(info.get("beta")),
        "trailing_eps": _signed_fraction(info.get("trailingEps")),
        "forward_eps": _signed_fraction(info.get("forwardEps")),
        "revenue_growth": _signed_fraction(info.get("revenueGrowth")),
        "earnings_growth": _signed_fraction(info.get("earningsGrowth")),
        "price_to_sales": _positive(info.get("priceToSalesTrailing12Months")),
    }


def _positive(value) -> float | None:
    try:
        value = float(value)
    except (TypeError, ValueError):
        return None
    return value if value > 0 else None


def _signed_fraction(value) -> float | None:
    """Accept any finite float — yfinance returns ROE/margins as fractions already
    (e.g. 0.15 == 15%). Reject non-finite values; allow negatives (loss-making firms)."""
    try:
        value = float(value)
    except (TypeError, ValueError):
        return None
    return value if value == value and abs(value) < 1e9 else None  # reject NaN / inf


def _normalize_debt_to_equity(value) -> float | None:
    """yfinance returns D/E as a percentage (50.0 == 50% == 0.5×). Normalize to a
    ratio so storage and display are consistent with other fraction fields."""
    value = _positive(value)  # D/E < 0 is unusual; skip negatives
    if value is None:
        return None
    return value / 100.0


def _normalize_yield(value) -> float | None:
    """yfinance (>=1.x) returns dividend yield as a percent *number*: 0.35 means
    0.35%, 2.38 means 2.38%. Normalize to a fraction (0.0035, 0.0238)."""
    value = _positive(value)
    if value is None:
        return None
    return value / 100.0
