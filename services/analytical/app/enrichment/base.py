"""Source-agnostic enrichment interface (ARCHITECTURE_TARGET.md §6.4).

Every enrichment backend (Yahoo now; FMP/EODHD/academic later) implements the
EnrichmentSource protocol. Callers never know which source produced a value, so
swapping or adding a backend is a config change, not a rewrite.
"""

from dataclasses import dataclass
from typing import Protocol


class RateLimitedError(Exception):
    """Raised when the upstream data provider (Yahoo Finance) rate-limits us.
    Using our own exception type keeps callers decoupled from yfinance internals."""


@dataclass
class Fundamentals:
    """Per-security fundamentals, normalized across sources.

    All ratio fields are positive-or-None: a None means "not available" (or not
    meaningful, e.g. negative earnings for P/E), never zero.
    """

    ticker: str
    trailing_pe: float | None = None
    forward_pe: float | None = None
    price_to_book: float | None = None
    peg_ratio: float | None = None
    ev_to_ebitda: float | None = None
    dividend_yield: float | None = None  # as a fraction, e.g. 0.018 == 1.8%
    return_on_equity: float | None = None  # fraction, e.g. 0.15 == 15%
    profit_margin: float | None = None   # fraction, e.g. 0.12 == 12%
    debt_to_equity: float | None = None  # ratio, e.g. 0.5 == 50% D/E
    market_cap: float | None = None
    revenue_growth: float | None = None    # fraction, latest YoY (quarterly, Yahoo)
    operating_margin: float | None = None  # fraction
    # Peer-group labels (Yahoo taxonomy); not metrics, never count as "data".
    sector: str | None = None
    industry: str | None = None


class EnrichmentSource(Protocol):
    name: str

    def fetch(self, tickers: list[str]) -> dict[str, Fundamentals]:
        """Return fundamentals keyed by ticker for whatever could be resolved.

        Tickers with no usable data are simply omitted from the result.
        """
        ...
