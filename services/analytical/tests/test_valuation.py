from app.metrics.valuation import compute_blended_valuation
from app.schemas import SecurityInput

from .conftest import StubSource, sample_securities


def test_blended_pe_is_weighted_harmonic_mean():
    result = compute_blended_valuation(sample_securities(), StubSource())
    # 0.5 / (0.30/30 + 0.20/35) = 31.8182
    assert result["metrics"]["blended_pe"]["value"] == 31.8182
    # equity_weight=0.60; PE contributors (AAPL+MSFT) = 0.50 → 0.50/0.60 = 0.8333
    assert result["metrics"]["blended_pe"]["coverage"] == 0.8333
    assert result["metrics"]["blended_pe"]["n"] == 2


def test_blended_pb_is_weighted_harmonic_mean():
    result = compute_blended_valuation(sample_securities(), StubSource())
    # 0.5 / (0.30/40 + 0.20/12) = 20.6897
    assert result["metrics"]["blended_pb"]["value"] == 20.6897


def test_dividend_yield_is_weighted_arithmetic_mean():
    result = compute_blended_valuation(sample_securities(), StubSource())
    # (0.30*0.005 + 0.20*0.008) / 0.5 = 0.0062
    assert result["metrics"]["dividend_yield"]["value"] == 0.0062


def test_universe_coverage_is_honest():
    result = compute_blended_valuation(sample_securities(), StubSource())
    u = result["universe"]
    assert u["securities_total"] == 4
    assert u["equity_total"] == 3
    assert u["equity_weight"] == 0.6
    assert u["resolved"] == 2
    assert u["resolved_weight"] == 0.5
    assert "1378" in u["unresolved_sample"]  # numeric code couldn't be resolved


def test_filters_holdings_below_min_weight():
    securities = [
        SecurityInput(identifier="AAPL", security_type="equity", weight=0.4),
        SecurityInput(identifier="MSFT", security_type="equity", weight=0.3),
        SecurityInput(identifier="TINY", security_type="equity", weight=0.0005),  # 5 bps
    ]
    result = compute_blended_valuation(securities, StubSource(), min_weight=0.001)
    u = result["universe"]
    assert u["equity_total"] == 3
    assert u["equity_considered"] == 2  # TINY (5 bps) is below the 10 bps threshold
    assert u["min_weight_threshold"] == 0.001
    assert u["capped"] is False


def test_max_holdings_is_a_safety_cap():
    securities = [
        SecurityInput(identifier=f"T{i}", security_type="equity", weight=0.01) for i in range(5)
    ]
    result = compute_blended_valuation(securities, StubSource(), min_weight=0.0, max_holdings=2)
    assert result["universe"]["equity_considered"] == 2
    assert result["universe"]["capped"] is True


def test_empty_portfolio_is_safe():
    result = compute_blended_valuation([], StubSource())
    assert result["metrics"]["blended_pe"]["value"] is None
    assert result["metrics"]["blended_pe"]["coverage"] == 0.0
    assert result["universe"]["resolved"] == 0


def test_source_name_recorded():
    result = compute_blended_valuation(sample_securities(), StubSource())
    assert result["source"] == "stub"
