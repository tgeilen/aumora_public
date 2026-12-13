from datetime import date

from app.enrichment.name_resolver import _candidate_score, looks_like_cross_listing
from app.insights.peers import outliers, peer_percentiles
from app.insights.signals import developments
from app.insights.valuation_history import band_stats, multiples_history


def _annual(years, **cols):
    """Newest-first annual periods; cols are lists aligned newest-first."""
    out = []
    for i, y in enumerate(years):
        p = {"period_end": f"{y}-12-31"}
        for k, vals in cols.items():
            p[k] = vals[i]
        out.append(p)
    return out


# --- valuation history ---------------------------------------------------------


def test_multiples_use_only_reported_years():
    periods = _annual(
        [2021, 2020],
        diluted_eps=[4.0, 2.0],
        diluted_shares=[10, 10],
        revenue=[200, 100],
        free_cash_flow=[50, 25],
    )
    prices = [(date(2021, 2, 1), 40.0), (date(2021, 3, 31), 40.0), (date(2022, 4, 1), 80.0)]
    series = multiples_history(prices, periods)
    # Feb 2021: FY2020 not yet reported (75-day lag) and FY2019 unknown -> skipped.
    assert [p["date"] for p in series] == ["2021-03-31", "2022-04-01"]
    assert series[0]["pe"] == 20.0  # 40 / FY2020 EPS 2
    assert series[0]["ps"] == 4.0  # 40*10 / 100
    assert series[1]["pe"] == 20.0  # 80 / FY2021 EPS 4
    assert series[1]["fiscal_year_end"] == "2021-12-31"


def test_multiples_skip_losses_and_convert_currency():
    periods = _annual(
        [2020], diluted_eps=[-1.0], diluted_shares=[10], revenue=[100], free_cash_flow=[-5]
    )
    series = multiples_history([(date(2021, 6, 1), 22.0)], periods, fx=lambda d: 1.1)
    assert series[0]["pe"] is None and series[0]["pfcf"] is None
    assert series[0]["ps"] == 2.0  # 220 / (100 * 1.1)


def test_band_stats_percentile_and_median():
    series = [
        {"date": str(i), "pe": float(v), "ps": None, "pfcf": None}
        for i, v in enumerate(range(10, 40))
    ]  # 30 months, 10..39
    stats = band_stats(series)
    assert set(stats) == {"pe"}
    pe = stats["pe"]
    assert pe["current"] == 39.0 and pe["percentile"] == 1.0
    assert pe["median"] == 24.5 and pe["min"] == 10.0


# --- developments ----------------------------------------------------------------


def test_developments_flag_margins_cash_and_dilution():
    years = [2023, 2022, 2021, 2020]
    periods = _annual(
        years,
        net_income=[10, 10, 10, 10],
        free_cash_flow=[4, 5, 6, 8],
        diluted_shares=[120, 110, 105, 100],
        cash=[1, 1, 1, 1],
        total_debt=[5, 5, 5, 5],
        share_buybacks=[0, 0, 0, 0],
    )
    ratios = [
        {
            "period_end": p["period_end"],
            "operating_margin": m,
            "net_margin": None,
            "revenue_growth": g,
            "debt_to_equity": None,
        }
        for p, m, g in zip(periods, [0.10, 0.12, 0.14, 0.16], [0.02, 0.10, 0.12, 0.11], strict=True)
    ]
    ids = {s["id"]: s["tone"] for s in developments(periods, ratios, [])}
    assert ids["margin_contracting"] == "warning"
    assert ids["weak_cash_conversion"] == "warning"  # 15 / 30 = 50%
    assert ids["dilution"] == "warning"  # ~6.3% a year
    assert ids["growth_slowing"] == "neutral"


def test_developments_positive_signals_and_ordering():
    periods = _annual(
        [2023, 2022],
        net_income=[5, -2],
        free_cash_flow=[None, None],
        cash=[10, 5],
        total_debt=[2, 2],
    )
    earnings = [{"eps_actual": 1.1, "eps_estimate": 1.0}] * 4
    signals = developments(periods, [{}, {}], earnings)
    assert [s["id"] for s in signals] == ["turned_profit", "net_cash", "beat_streak"]


# --- peers -------------------------------------------------------------------------


def test_peer_percentiles_need_enough_peers_and_exclude_self():
    peers = [
        {"ticker": f"T{i}", "industry": "Software", "trailing_pe": float(i)} for i in range(20)
    ]
    peers.append({"ticker": "ME", "industry": "Software", "trailing_pe": 18.5})
    out = peer_percentiles({"ticker": "ME", "trailing_pe": 18.5}, peers, "Software")
    assert out["group"] == "industry" and out["group_size"] == 20
    pe = out["metrics"]["trailing_pe"]
    assert pe["percentile"] == 0.95 and pe["median"] == 9.5
    assert outliers(out)[0]["side"] == "high"
    thin = peer_percentiles({"ticker": "ME", "trailing_pe": 1.0}, peers[:5], None)
    assert thin["metrics"] == {}


# --- listing choice ------------------------------------------------------------------


def test_home_listing_beats_cross_listing():
    apple_us = {"symbol": "AAPL", "exchange": "NMS", "longname": "Apple Inc."}
    apple_lse = {"symbol": "0R2V.L", "exchange": "LSE", "longname": "Apple Inc."}
    args = ("APPLE INC", "Vereinigte Staaten", "AAPL")
    assert _candidate_score(apple_us, *args) > _candidate_score(apple_lse, *args)
    assert looks_like_cross_listing("NVDA.MX", "Vereinigte Staaten")
    assert looks_like_cross_listing("KBC.VI", "Belgien")
    assert not looks_like_cross_listing("KBC.BR", "Belgien")
    assert not looks_like_cross_listing("MSFT", "Vereinigte Staaten")
