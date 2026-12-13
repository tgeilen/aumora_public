"""Shared test fixtures: a stub enrichment source with canned fundamentals so
tests never touch yfinance or the network."""

import pytest

from app.db import identifier_mappings_repo
from app.enrichment.base import Fundamentals
from app.schemas import SecurityInput

STUB_DATA = {
    "AAPL": Fundamentals("AAPL", trailing_pe=30.0, price_to_book=40.0, dividend_yield=0.005),
    "MSFT": Fundamentals("MSFT", trailing_pe=35.0, price_to_book=12.0, dividend_yield=0.008),
}


class StubSource:
    name = "stub"

    def __init__(self, data=None):
        self.data = data if data is not None else STUB_DATA

    def fetch(self, tickers):
        return {t: self.data[t] for t in tickers if t in self.data}


def sample_securities():
    """30% AAPL + 20% MSFT (resolvable) + 10% a numeric HK code (unresolvable)
    + 40% a bond (non-equity). Total weight = 1.0; equity weight = 0.60."""
    return [
        SecurityInput(identifier="AAPL", security_type="equity", weight=0.30),
        SecurityInput(identifier="MSFT", security_type="equity", weight=0.20),
        SecurityInput(identifier="1378", security_type="equity", weight=0.10),
        SecurityInput(identifier="FNBO5032", security_type="bond", weight=0.40),
    ]


@pytest.fixture(autouse=True)
def no_db_identifier_mappings(monkeypatch):
    """Ticker resolution must not depend on whatever the local DB's mapping table
    holds (a production copy maps e.g. AAPL to a cross-listing): tests exercise
    the pattern fallback unless they stub a mapping themselves."""
    monkeypatch.setattr(identifier_mappings_repo, "get_yahoo_ticker", lambda identifier: None)
