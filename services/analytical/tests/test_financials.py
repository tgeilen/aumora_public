"""Financials: SEC companyfacts parsing, Yahoo frame mapping, derived metrics,
source selection and the /financials endpoint. Offline: synthetic facts shaped
like real EDGAR responses, stub sources for the endpoint."""

import pandas as pd
import pytest
from fastapi.testclient import TestClient

from app import main
from app.enrichment.base import RateLimitedError
from app.financials.analysis import derive, summarize
from app.financials.edgar import _split_step, adjust_for_splits, names_match, parse_companyfacts
from app.financials.service import build_financials
from app.financials.yahoo import earnings_from_frame, periods_from_frames


def _fy(end, start, val, filed, form="10-K"):
    return {"start": start, "end": end, "val": val, "filed": filed, "form": form, "fp": "FY"}


def _bs(end, val, filed, form="10-K"):
    return {"end": end, "val": val, "filed": filed, "form": form, "fp": "FY"}


def _us_gaap_facts():
    usd = lambda rows: {"units": {"USD": rows}}  # noqa: E731
    return {
        "entityName": "Example Corp",
        "facts": {
            "us-gaap": {
                # Tag change mid-history: older years only under "Revenues".
                "Revenues": usd([_fy("2023-12-31", "2023-01-01", 80.0, "2024-02-01")]),
                "RevenueFromContractWithCustomerExcludingAssessedTax": usd(
                    [
                        _fy("2025-12-31", "2025-01-01", 120.0, "2026-02-01"),
                        _fy("2024-12-31", "2024-01-01", 100.0, "2025-02-01"),
                        # restated in the next 10-K: the later filing wins
                        _fy("2024-12-31", "2024-01-01", 101.0, "2026-02-01"),
                        # Q4-only row inside a 10-K: must be ignored
                        _fy("2025-12-31", "2025-10-01", 35.0, "2026-02-01"),
                    ]
                ),
                "NetIncomeLoss": usd(
                    [
                        _fy("2025-12-31", "2025-01-01", 24.0, "2026-02-01"),
                        _fy("2024-12-31", "2024-01-01", 20.0, "2025-02-01"),
                        _fy("2023-12-31", "2023-01-01", 16.0, "2024-02-01"),
                    ]
                ),
                "EarningsPerShareDiluted": {
                    "units": {
                        "USD/shares": [
                            _fy("2025-12-31", "2025-01-01", 2.4, "2026-02-01"),
                            _fy("2024-12-31", "2024-01-01", 2.0, "2025-02-01"),
                            # pre 2:1 split, never restated -> must be halved
                            _fy("2023-12-31", "2023-01-01", 3.2, "2024-02-01"),
                        ]
                    }
                },
                "NetCashProvidedByUsedInOperatingActivities": usd(
                    [_fy("2025-12-31", "2025-01-01", 30.0, "2026-02-01")]
                ),
                "PaymentsToAcquirePropertyPlantAndEquipment": usd(
                    [_fy("2025-12-31", "2025-01-01", 6.0, "2026-02-01")]
                ),
                "StockholdersEquity": usd(
                    [_bs("2025-12-31", 60.0, "2026-02-01"), _bs("2024-12-31", 50.0, "2025-02-01")]
                ),
                "LongTermDebt": usd([_bs("2025-12-31", 40.0, "2026-02-01")]),
                "CommercialPaper": usd([_bs("2025-12-31", 5.0, "2026-02-01")]),
            }
        },
    }


def test_parse_companyfacts_us_gaap():
    r = parse_companyfacts(_us_gaap_facts(), max_periods=10)
    assert r["currency"] == "USD" and r["name"] == "Example Corp"
    p = {x["period_end"]: x for x in r["periods"]}
    assert [x["period_end"] for x in r["periods"]] == ["2025-12-31", "2024-12-31", "2023-12-31"]
    assert p["2025-12-31"]["revenue"] == 120.0  # not the Q4-only 35
    assert p["2024-12-31"]["revenue"] == 101.0  # restatement wins
    assert p["2023-12-31"]["revenue"] == 80.0  # older tag fills the gap
    assert p["2025-12-31"]["free_cash_flow"] == 24.0  # 30 - 6
    assert p["2025-12-31"]["total_debt"] == 45.0  # long-term + commercial paper
    assert p["2023-12-31"]["diluted_eps"] == pytest.approx(1.6)  # split-adjusted
    assert r["split_adjusted"] is True


def test_ifrs_filer_keeps_reporting_currency():
    facts = {
        "entityName": "Euro SE",
        "facts": {
            "ifrs-full": {
                "Revenue": {
                    "units": {
                        "EUR": [
                            _fy("2025-12-31", "2025-01-01", 36.8, "2026-02-26", "20-F"),
                            _fy("2024-12-31", "2024-01-01", 34.2, "2025-02-26", "20-F"),
                        ]
                    }
                },
                "ProfitLossAttributableToOwnersOfParent": {
                    "units": {"EUR": [_fy("2025-12-31", "2025-01-01", 7.2, "2026-02-26", "20-F")]}
                },
                # USD convenience translation only: must not leak into the EUR series
                "CashFlowsFromUsedInOperatingActivities": {
                    "units": {"USD": [_fy("2025-12-31", "2025-01-01", 99.0, "2026-02-26", "20-F")]}
                },
                "LongtermBorrowings": {
                    "units": {"EUR": [_bs("2025-12-31", 5.0, "2026-02-26", "20-F")]}
                },
                "CurrentBorrowingsAndCurrentPortionOfNoncurrentBorrowings": {
                    "units": {"EUR": [_bs("2025-12-31", 1.0, "2026-02-26", "20-F")]}
                },
            }
        },
    }
    r = parse_companyfacts(facts, max_periods=5)
    latest = r["periods"][0]
    assert r["currency"] == "EUR"
    assert latest["operating_cash_flow"] is None
    assert latest["total_debt"] == 6.0


def test_split_detection_ignores_normal_share_changes():
    assert _split_step(1.05) == 1.0 and _split_step(0.9) == 1.0
    assert _split_step(3.8) == 4  # 4:1 split net of buybacks
    assert _split_step(10.3) == 10
    assert _split_step(0.5) == pytest.approx(0.5)  # 1:2 reverse split
    assert _split_step(2.6) == 1.0  # no plausible split factor nearby

    periods = [{"net_income": 10.0, "diluted_eps": 1.0}, {"net_income": 9.0, "diluted_eps": 0.95}]
    assert adjust_for_splits(periods) is False
    assert periods[1]["diluted_eps"] == 0.95


def test_cumulative_splits_apply_once_each():
    # 10:1 between y1/y2 and 4:1 between y3/y4 (NVIDIA-like): y4 is /40.
    periods = [
        {"net_income": 100.0, "diluted_eps": 4.0},
        {"net_income": 70.0, "diluted_eps": 2.8},
        {"net_income": 30.0, "diluted_eps": 12.0},
        {"net_income": 4.0, "diluted_eps": 6.4},
    ]
    assert adjust_for_splits(periods)
    assert [round(p["diluted_eps"], 4) for p in periods] == [4.0, 2.8, 1.2, 0.16]


def test_names_match_guards_cross_exchange_collisions():
    assert names_match("SAP SE", "SAP SE")
    assert names_match("ASML HOLDING NV", "ASML Holding N.V.")
    assert names_match("Toyota Motor Corp", "TOYOTA MOTOR CORPORATION")
    assert not names_match("AAR CORP", "Airbus SE")
    assert not names_match("", "Airbus SE")


def test_yahoo_frames_map_to_items():
    cols = [pd.Timestamp("2025-12-31"), pd.Timestamp("2024-12-31"), pd.Timestamp("2021-12-31")]
    income = pd.DataFrame(
        {
            cols[0]: [120.0, 60.0, 24.0, 2.4],
            cols[1]: [100.0, 50.0, 20.0, 2.0],
            cols[2]: [float("nan")] * 4,
        },
        index=["Total Revenue", "Gross Profit", "Net Income", "Diluted EPS"],
    )
    cash = pd.DataFrame(
        {cols[0]: [30.0, -6.0, -3.0]},
        index=["Operating Cash Flow", "Capital Expenditure", "Cash Dividends Paid"],
    )
    periods = periods_from_frames([income, cash, None], max_periods=5)

    assert [p["period_end"] for p in periods] == ["2025-12-31", "2024-12-31"]  # empty col dropped
    assert periods[0]["capex"] == 6.0 and periods[0]["dividends_paid"] == 3.0  # outflows positive
    assert periods[0]["free_cash_flow"] == 24.0


def test_earnings_frame():
    df = pd.DataFrame(
        {"epsActual": [2.1, 2.0], "epsEstimate": [1.98, 1.9], "surprisePercent": [0.06, 0.05]},
        index=[pd.Timestamp("2026-06-30"), pd.Timestamp("2026-09-30")],
    )
    rows = earnings_from_frame(df)
    assert rows[0]["quarter"] == "2026-09-30" and rows[0]["eps_actual"] == 2.0


def test_derive_and_summarize():
    periods = [
        {
            "period_end": "2025-12-31",
            "revenue": 121.0,
            "gross_profit": 60.5,
            "net_income": 24.2,
            "free_cash_flow": 12.1,
            "total_equity": 100.0,
            "total_debt": 50.0,
            "diluted_eps": 2.42,
        },
        {"period_end": "2024-12-31", "revenue": 110.0, "net_income": -5.0, "diluted_eps": -0.5},
        {"period_end": "2023-12-31", "revenue": 100.0, "net_income": 20.0, "diluted_eps": 2.0},
    ]
    r = derive(periods, "annual")
    assert r[0]["gross_margin"] == 0.5 and r[0]["return_on_equity"] == 0.242
    assert r[0]["revenue_growth"] == 0.1
    assert r[0]["net_income_growth"] is None  # off a loss: not meaningful
    s = summarize(periods, "annual")
    assert s["years_covered"] == 2 and s["revenue_cagr"] == pytest.approx(0.1)
    assert summarize(periods, "quarterly") == {}


class _StubYahoo:
    def __init__(self, result=None, error=None):
        self.result, self.error, self.calls = result, error, []

    def fetch(self, ticker, frequency, max_periods):
        self.calls.append((ticker, frequency))
        if self.error:
            raise self.error
        return self.result

    def earnings(self, ticker):
        return [{"quarter": "2026-09-30", "eps_actual": 2.1}]


class _StubEdgar:
    enabled = True

    def __init__(self, cik=320193, result=None, error=None):
        self.cik, self.result, self.error = cik, result, error

    def match_cik(self, ticker, name):
        if self.error:
            raise self.error
        return self.cik

    def fetch(self, cik, max_periods):
        return self.result


_P = [
    {"period_end": "2025-12-31", "revenue": 120.0},
    {"period_end": "2024-12-31", "revenue": 100.0},
]


def test_annual_prefers_sec_and_adds_yahoo_earnings():
    sec = {
        "source": "sec",
        "name": "Example",
        "currency": "USD",
        "periods": list(_P),
        "earnings": [],
    }
    yahoo = _StubYahoo()
    r = build_financials("AAPL", "Apple", "annual", 5, "auto", yahoo, _StubEdgar(result=sec))
    assert r["source"] == "sec" and r["sec_cik"] == 320193
    assert r["earnings"][0]["eps_actual"] == 2.1
    assert yahoo.calls == []  # statements not refetched from Yahoo


def test_falls_back_to_yahoo_when_sec_fails_or_quarterly():
    yahoo_res = {"source": "yahoo", "name": "X", "currency": "EUR", "periods": list(_P)}
    r = build_financials(
        "AIR.PA",
        "Airbus",
        "annual",
        5,
        "auto",
        _StubYahoo(yahoo_res),
        _StubEdgar(error=OSError("down")),
    )
    assert r["source"] == "yahoo" and "unavailable" in r["notes"][0]

    r = build_financials(
        "AAPL", "Apple", "quarterly", 5, "sec", _StubYahoo(yahoo_res), _StubEdgar()
    )
    assert r["source"] == "yahoo" and "annual only" in r["notes"][0]

    r = build_financials(
        "ZZZ",
        None,
        "annual",
        5,
        "auto",
        _StubYahoo(error=RateLimitedError("x")),
        _StubEdgar(cik=None),
    )
    assert r["status"] == "not_found" and r["rate_limited"] is True


def test_financials_endpoint_resolves_and_delegates():
    yahoo_res = {"source": "yahoo", "name": "X", "currency": "USD", "periods": list(_P)}
    stub = _StubYahoo(yahoo_res)
    main.app.dependency_overrides[main.get_financials_sources] = lambda: (stub, None)
    try:
        client = TestClient(main.app)
        body = client.post(
            "/financials",
            json={
                "identifier": "MSFT",
                "security_type": "equity",
                "frequency": "quarterly",
                "periods": 4,
            },
        ).json()
        assert body["status"] == "ok" and stub.calls == [("MSFT", "quarterly")]
        assert (
            client.post("/financials", json={"identifier": "X", "periods": 99}).status_code == 422
        )
        bond = client.post("/financials", json={"identifier": "FNBO5032", "security_type": "bond"})
        assert bond.json()["status"] == "unresolved"
    finally:
        main.app.dependency_overrides.pop(main.get_financials_sources, None)


def test_batch_instrument_lookup_keeps_order(monkeypatch):
    from app.enrichment.base import Fundamentals

    class Src:
        def fetch_profile(self, ticker):
            return {
                "fundamentals": Fundamentals(ticker, trailing_pe=float(len(ticker))),
                "profile": {"price": 1.0},
            }

    monkeypatch.setattr(main.repo, "upsert_many", lambda f: None)
    main.app.dependency_overrides[main.get_profile_source] = lambda: Src()
    try:
        body = (
            TestClient(main.app)
            .post(
                "/enrichment/instruments",
                json={
                    "instruments": [
                        {"identifier": "AAPL", "security_type": "equity"},
                        {"identifier": "X", "yahoo_ticker": "SAP.DE"},
                    ]
                },
            )
            .json()
        )
        assert [r["ticker"] for r in body["results"]] == ["AAPL", "SAP.DE"]
        assert body["results"][1]["fundamentals"]["trailing_pe"] == 6.0
    finally:
        main.app.dependency_overrides.pop(main.get_profile_source, None)
