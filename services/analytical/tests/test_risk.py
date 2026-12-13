"""Risk-metric tests — deterministic, offline (synthetic price series)."""

from datetime import date, timedelta

import numpy as np
from fastapi.testclient import TestClient

from app.main import app
from app.metrics.risk import (
    _WINSOR_MAX,
    TRADING_DAYS,
    _window_metrics,
    _winsorize,
    compute_risk,
)
from app.schemas import RiskPosition

client = TestClient(app)


def _dates(n: int, start: date = date(2020, 1, 1)) -> list[str]:
    return [(start + timedelta(days=i)).isoformat() for i in range(n)]


def _series(dates: list[str], prices) -> dict[str, float]:
    return {d: float(p) for d, p in zip(dates, prices, strict=False)}


def _geom_walk(n: int, seed: int = 0, mu: float = 0.0005, sigma: float = 0.01):
    rng = np.random.default_rng(seed)
    rets = rng.normal(mu, sigma, n - 1)
    return 100.0 * np.cumprod(np.concatenate([[1.0], 1.0 + rets]))


def test_position_equal_to_benchmark_has_unit_beta():
    n = 300
    ds = _dates(n)
    prices = _geom_walk(n).tolist()
    bench = _series(ds, prices)
    pos = [RiskPosition(identifier="X", weight=1.0, series=_series(ds, prices))]

    w = compute_risk(pos, bench, windows=[1])["windows"][0]
    assert w["days_used"] == min(TRADING_DAYS, n - 1)
    assert abs(w["beta"] - 1.0) < 1e-6
    assert abs(w["correlation"] - 1.0) < 1e-6
    assert abs(w["r_squared"] - 1.0) < 1e-6


def test_winsorize_leaves_clean_returns_untouched():
    rng = np.random.default_rng(1)
    r = rng.normal(0.0, 0.01, 500)  # ~1% daily, no glitches
    out = _winsorize(r)
    assert np.array_equal(out, r)


def test_winsorize_clips_a_price_glitch_and_tames_volatility():
    # 500 calm days plus one spurious +50x tick that reverts the next day.
    rng = np.random.default_rng(2)
    r = rng.normal(0.0, 0.01, 500)
    r[250] = 49.0    # +4900% (price momentarily 50x)
    r[251] = -0.98   # reverts
    out = _winsorize(r)

    assert out.max() <= _WINSOR_MAX + 1e-9
    assert out.min() >= -_WINSOR_MAX - 1e-9
    # Raw series implies absurd annualized vol; winsorized is back in single digits.
    raw_vol = float(np.std(r, ddof=1) * np.sqrt(TRADING_DAYS))
    clean_vol = float(np.std(out, ddof=1) * np.sqrt(TRADING_DAYS))
    assert raw_vol > 20.0          # >2000% before
    assert clean_vol < 5.0         # <500% after — no longer dominates the cloud


def test_glitch_position_does_not_blow_up_instrument_volatility():
    # An instrument whose price has one bad tick should report a sane scatter vol.
    n = 300
    ds = _dates(n)
    clean = _geom_walk(n, seed=5)
    glitch = clean.copy()
    glitch[150] *= 50.0  # one spurious 50x print
    bench = _series(ds, clean.tolist())
    pos = [
        RiskPosition(identifier="OK", weight=0.5, series=_series(ds, clean.tolist())),
        RiskPosition(identifier="GLITCH", weight=0.5, series=_series(ds, glitch.tolist())),
    ]
    charts = compute_risk(pos, bench, windows=[1])["charts"]
    glitch_pt = next(i for i in charts["instruments"] if i["identifier"] == "GLITCH")
    assert glitch_pt["volatility"] < 5.0  # would be tens-of-times higher unclipped


def test_flat_prices_have_zero_vol_and_no_drawdown():
    # Flat prices → exactly-zero daily returns → vol is exactly 0 (no FP dust).
    n = 120
    ds = _dates(n)
    prices = [100.0] * n
    bench = _series(ds, prices)
    pos = [RiskPosition(identifier="X", weight=1.0, series=_series(ds, prices))]

    w = compute_risk(pos, bench, windows=[1])["windows"][0]
    assert w["volatility"] == 0.0
    assert w["sharpe"] is None  # undefined when vol is zero
    assert w["max_drawdown"] == 0.0
    assert w["current_drawdown"] == 0.0


def test_two_identical_positions_reproduce_single_series():
    # Renormalization check: 0.2 + 0.2 over identical series == one 0.4 series.
    n = 200
    ds = _dates(n)
    prices = _geom_walk(n, seed=7).tolist()
    bench = _series(ds, prices)
    pos = [
        RiskPosition(identifier="A", weight=0.2, series=_series(ds, prices)),
        RiskPosition(identifier="B", weight=0.2, series=_series(ds, prices)),
    ]

    result = compute_risk(pos, bench, windows=[1])
    assert abs(result["windows"][0]["beta"] - 1.0) < 1e-6
    assert result["coverage"]["positions_covered"] == 2
    assert abs(result["coverage"]["weight_covered"] - 0.4) < 1e-9


def test_coverage_excludes_positions_without_history():
    n = 60
    ds = _dates(n)
    prices = [100.0 + i for i in range(n)]
    bench = _series(ds, prices)
    pos = [
        RiskPosition(identifier="HAS", weight=0.6, series=_series(ds, prices)),
        RiskPosition(identifier="NONE", weight=0.4, series={}),
    ]

    cov = compute_risk(pos, bench, windows=[1])["coverage"]
    assert cov["positions_total"] == 2
    assert cov["positions_covered"] == 1
    assert abs(cov["weight_covered"] - 0.6) < 1e-9


def test_window_metrics_drawdown_and_var_directly():
    # 39 flat days, then a single -50% day: peak-to-last drawdown is exactly -0.5.
    rp = np.array([0.0] * 39 + [-0.5])
    out = _window_metrics(rp, None, 0.04, 1)
    assert out["max_drawdown"] == -0.5
    assert out["current_drawdown"] == -0.5
    # 99% tail is at least as extreme as the 95% tail.
    assert out["var_99"] >= out["var_95"]
    assert out["es_99"] >= out["es_95"]


def test_short_history_yields_null_metrics():
    n = 20  # 19 returns, below the 30-day minimum
    ds = _dates(n)
    prices = [100.0 + i for i in range(n)]
    bench = _series(ds, prices)
    pos = [RiskPosition(identifier="X", weight=1.0, series=_series(ds, prices))]

    w = compute_risk(pos, bench, windows=[1])["windows"][0]
    assert w["days_used"] == 19
    assert w["volatility"] is None


def test_empty_positions_is_safe():
    result = compute_risk([], {}, windows=[1, 3])
    assert result["coverage"]["positions_covered"] == 0
    assert all(win["volatility"] is None for win in result["windows"])


def test_charts_block_has_scatter_frontier_correlation_and_series():
    n = 400
    ds = _dates(n)
    bench_prices = _geom_walk(n, seed=1).tolist()
    a_prices = _geom_walk(n, seed=2).tolist()
    b_prices = _geom_walk(n, seed=3).tolist()
    pos = [
        RiskPosition(identifier="A", weight=0.6, series=_series(ds, a_prices)),
        RiskPosition(identifier="B", weight=0.4, series=_series(ds, b_prices)),
    ]
    charts = compute_risk(pos, _series(ds, bench_prices), windows=[1])["charts"]
    assert charts is not None

    # Scatter: one point per instrument + a portfolio point + benchmark point
    assert {p["identifier"] for p in charts["instruments"]} == {"A", "B"}
    assert "volatility" in charts["portfolio"] and "annualized_return" in charts["portfolio"]
    assert charts["benchmark"] is not None

    # Frontier cloud present with highlighted points
    assert len(charts["frontier"]["cloud"]) > 100
    assert "sharpe" in charts["frontier"]["max_sharpe"]

    # Correlation matrix is square over the two instruments, unit diagonal
    assert charts["correlation_labels"] == ["A", "B"]
    assert len(charts["correlation_matrix"]) == 2
    assert charts["correlation_matrix"][0][0] == 1.0

    # Series are aligned and cumulative starts at 100
    days = len(charts["dates"])
    assert len(charts["cumulative_portfolio"]) == days
    assert len(charts["drawdown"]) == days
    assert len(charts["cumulative_benchmark"]) == days
    assert charts["cumulative_portfolio"][0] == 100.0
    assert all(d <= 0 for d in charts["drawdown"])  # drawdown is never positive


def test_attribution_contributions_sum_to_portfolio_vol():
    n = 400
    ds = _dates(n)
    bench_prices = _geom_walk(n, seed=1).tolist()
    a_prices = _geom_walk(n, seed=2, sigma=0.02).tolist()  # higher vol
    b_prices = _geom_walk(n, seed=3, sigma=0.008).tolist()  # lower vol
    pos = [
        RiskPosition(identifier="A", weight=0.6, series=_series(ds, a_prices)),
        RiskPosition(identifier="B", weight=0.4, series=_series(ds, b_prices)),
    ]
    attr = compute_risk(pos, _series(ds, bench_prices), windows=[1])["attribution"]
    assert attr is not None

    rows = attr["positions"]
    assert {r["identifier"] for r in rows} == {"A", "B"}
    # Euler decomposition: component risk contributions sum to portfolio vol,
    # and the percentages sum to 1.
    assert abs(sum(r["risk_contribution"] for r in rows) - attr["portfolio_volatility"]) < 1e-3
    assert abs(sum(r["percent_of_risk"] for r in rows) - 1.0) < 1e-3
    # The higher-vol, heavier name carries more risk than its weight.
    a = next(r for r in rows if r["identifier"] == "A")
    assert a["percent_of_risk"] > a["weight"]
    assert a["risk_to_weight"] > 1.0
    # Diversification never increases total vol vs the weighted-average standalone.
    assert attr["diversification_ratio"] >= 1.0
    assert attr["weighted_avg_volatility"] >= attr["portfolio_volatility"] - 1e-9


def test_attribution_absent_without_enough_history():
    n = 20
    ds = _dates(n)
    prices = [100.0 + i for i in range(n)]
    pos = [RiskPosition(identifier="A", weight=1.0, series=_series(ds, prices))]
    assert compute_risk(pos, _series(ds, prices), windows=[1])["attribution"] is None


def test_charts_absent_without_enough_history():
    n = 20
    ds = _dates(n)
    prices = [100.0 + i for i in range(n)]
    pos = [RiskPosition(identifier="A", weight=1.0, series=_series(ds, prices))]
    assert compute_risk(pos, _series(ds, prices), windows=[1])["charts"] is None


def test_efficient_frontier_curve_is_monotone_and_anchored():
    n = 400
    ds = _dates(n)
    bench = _series(ds, _geom_walk(n, seed=1).tolist())
    pos = [
        RiskPosition(identifier="A", weight=0.5,
                     series=_series(ds, _geom_walk(n, seed=2).tolist())),
        RiskPosition(identifier="B", weight=0.3,
                     series=_series(ds, _geom_walk(n, seed=3).tolist())),
        RiskPosition(identifier="C", weight=0.2,
                     series=_series(ds, _geom_walk(n, seed=4).tolist())),
    ]
    fr = compute_risk(pos, bench, windows=[1])["charts"]["frontier"]
    curve = fr["curve"]
    assert len(curve) >= 2

    vols = [p["volatility"] for p in curve]
    rets = [p["ret"] for p in curve]
    assert vols == sorted(vols)                                  # sorted by vol
    pairs = zip(rets, rets[1:], strict=False)
    assert all(b >= a - 1e-9 for a, b in pairs)                 # return non-decreasing

    # The curve is the *left boundary* of the cloud: its min-variance end is no
    # riskier than the best random draw, and is the leftmost frontier point.
    assert fr["min_variance"]["volatility"] == curve[0]["volatility"]
    assert curve[0]["volatility"] <= min(p["volatility"] for p in fr["cloud"]) + 1e-2
    # Max-Sharpe anchor is the best-Sharpe point on the curve.
    assert fr["max_sharpe"]["sharpe"] == max(p["sharpe"] for p in curve)


def test_single_instrument_has_no_frontier_or_correlation():
    n = 300
    ds = _dates(n)
    prices = _geom_walk(n, seed=5).tolist()
    pos = [RiskPosition(identifier="ONLY", weight=1.0, series=_series(ds, prices))]
    charts = compute_risk(pos, _series(ds, prices), windows=[1])["charts"]
    assert charts is not None
    assert charts["frontier"] is None          # needs >= 2 instruments
    assert charts["correlation_matrix"] == []
    assert len(charts["instruments"]) == 1


def test_risk_endpoint_returns_windows():
    n = 300
    ds = _dates(n)
    prices = _geom_walk(n, seed=3).tolist()
    payload = {
        "positions": [{"identifier": "X", "weight": 1.0, "series": _series(ds, prices)}],
        "benchmark_series": _series(ds, prices),
        "windows": [1, 3],
    }
    response = client.post("/metrics/risk", json=payload)
    assert response.status_code == 200
    body = response.json()
    assert body["benchmark"] == "MSCI ACWI"
    assert [w["window_years"] for w in body["windows"]] == [1, 3]
    assert body["coverage"]["positions_covered"] == 1
