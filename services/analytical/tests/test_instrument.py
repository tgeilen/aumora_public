"""/enrichment/instrument — single-instrument fundamentals for the agent.
A stub profile source and monkeypatched repo keep this offline and DB-free."""

from datetime import UTC, datetime

import pytest
from fastapi.testclient import TestClient

from app import main
from app.enrichment.base import Fundamentals, RateLimitedError
from app.enrichment.yahoo import fundamentals_from_info, profile_from_info

client = TestClient(main.app)


class StubProfileSource:
    def __init__(self, result=None, error=None):
        self.result, self.error, self.calls = result, error, []

    def fetch_profile(self, ticker):
        self.calls.append(ticker)
        if self.error:
            raise self.error
        return self.result


@pytest.fixture
def repo_calls(monkeypatch):
    calls = {"upsert": [], "cached": None}
    monkeypatch.setattr(main.repo, "upsert_many", lambda f: calls["upsert"].append(f))
    monkeypatch.setattr(main.repo, "get_one_with_timestamp", lambda t: calls["cached"])
    return calls


def _use(source):
    main.app.dependency_overrides[main.get_profile_source] = lambda: source


@pytest.fixture(autouse=True)
def _reset_overrides():
    yield
    main.app.dependency_overrides.pop(main.get_profile_source, None)


def test_live_lookup_returns_fundamentals_profile_and_refreshes_cache(repo_calls):
    source = StubProfileSource({
        "fundamentals": Fundamentals("AAPL", trailing_pe=31.2, forward_pe=27.5),
        "profile": {"price": 230.0, "currency": "USD"},
    })
    _use(source)

    body = client.post("/enrichment/instrument",
                       json={"identifier": "AAPL", "security_type": "Equity"}).json()

    assert source.calls == ["AAPL"]  # clean US ticker resolved by pattern
    assert body["status"] == "ok" and body["source"] == "live"
    assert body["fundamentals"]["trailing_pe"] == 31.2
    assert "ticker" not in body["fundamentals"]
    assert body["profile"]["price"] == 230.0
    assert list(repo_calls["upsert"][0]) == ["AAPL"]


def test_explicit_yahoo_ticker_wins_over_identifier(repo_calls):
    source = StubProfileSource({"fundamentals": None, "profile": {"price": 98.0}})
    _use(source)

    body = client.post("/enrichment/instrument",
                       json={"identifier": "EUNL", "security_type": "etf",
                             "yahoo_ticker": "EUNL.DE"}).json()

    assert source.calls == ["EUNL.DE"]
    assert body["status"] == "ok" and body["fundamentals"] == {}
    assert repo_calls["upsert"] == []  # nothing to cache without ratios


def test_rate_limited_falls_back_to_cache_with_its_age(repo_calls):
    fetched = datetime(2026, 11, 20, 12, 0, tzinfo=UTC)
    repo_calls["cached"] = (Fundamentals("MSFT", trailing_pe=35.0), fetched)
    _use(StubProfileSource(error=RateLimitedError("429")))

    body = client.post("/enrichment/instrument",
                       json={"identifier": "MSFT", "security_type": "equity"}).json()

    assert body["source"] == "cache"
    assert body["as_of"].startswith("2026-11-20")
    assert body["fundamentals"]["trailing_pe"] == 35.0


def test_not_found_when_neither_live_nor_cache(repo_calls):
    _use(StubProfileSource(result=None))
    body = client.post("/enrichment/instrument",
                       json={"identifier": "ZZZZ", "security_type": "equity"}).json()
    assert body == {"status": "not_found", "ticker": "ZZZZ", "rate_limited": False}


def test_unresolvable_identifier_is_reported(repo_calls, monkeypatch):
    _use(StubProfileSource())
    body = client.post("/enrichment/instrument",
                       json={"identifier": "FNBO5032", "security_type": "bond"}).json()
    assert body["status"] == "unresolved"


def test_info_normalization():
    info = {"trailingPE": 31.2, "forwardPE": -4, "dividendYield": 0.45,
            "debtToEquity": 150.0, "trailingPegRatio": 2.1,
            "currency": "GBp", "currentPrice": 1234.0, "fiftyTwoWeekHigh": 1500.0,
            "fiftyTwoWeekLow": 1000.0, "beta": 1.1, "longName": "Acme plc"}

    f = fundamentals_from_info("ACME.L", info)
    assert f.trailing_pe == 31.2
    assert f.forward_pe is None  # negative earnings -> not meaningful
    assert f.dividend_yield == pytest.approx(0.0045)
    assert f.debt_to_equity == pytest.approx(1.5)
    assert f.peg_ratio == 2.1  # falls back to trailingPegRatio

    p = profile_from_info(info)
    assert p["currency"] == "GBP" and p["price"] == pytest.approx(12.34)
    assert p["fifty_two_week_high"] == pytest.approx(15.0)
    assert fundamentals_from_info("X", {}) is None
