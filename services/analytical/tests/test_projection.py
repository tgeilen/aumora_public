from app.metrics.projection import project


def test_projection_shape_and_bands():
    r = project(value=100_000, expected_return=0.07, volatility=0.15, years=10,
                monthly_contribution=500, goal=300_000, n_sims=20_000, seed=1)

    # One snapshot per full year plus the start.
    assert r["years"] == list(range(0, 11))
    assert len(r["percentiles"]["p50"]) == 11
    # Start value is exact across every percentile.
    assert r["percentiles"]["p50"][0] == 100_000.0
    assert r["percentiles"]["p10"][0] == 100_000.0
    # Percentile bands are ordered at the horizon.
    p = r["percentiles"]
    assert p["p10"][-1] < p["p50"][-1] < p["p90"][-1]
    # Median grows over time (positive drift + contributions).
    assert p["p50"][-1] > p["p50"][0]
    assert 0.0 <= r["probability_of_goal"] <= 1.0


def test_invested_tracks_contributions_and_splits_growth():
    r = project(value=100_000, expected_return=0.07, volatility=0.15, years=10,
                monthly_contribution=500, goal=300_000, n_sims=20_000, seed=1)

    # Cost basis line aligns with the year snapshots and starts at the value.
    assert len(r["invested"]) == len(r["years"])
    assert r["invested"][0] == 100_000.0
    # 100k + 500/mo * 120 months = 160k put in over the horizon.
    assert r["total_invested"] == 160_000.0
    assert r["total_contributions"] == 60_000.0
    # Median terminal = capital in + median growth.
    t = r["terminal"]
    assert abs((t["p50"] - r["total_invested"]) - t["median_growth"]) < 0.01


def test_projection_is_deterministic_with_seed():
    a = project(value=50_000, expected_return=0.06, volatility=0.18, years=5, seed=7)
    b = project(value=50_000, expected_return=0.06, volatility=0.18, years=5, seed=7)
    assert a["terminal"] == b["terminal"]


def test_higher_contribution_raises_the_median():
    base = project(value=50_000, expected_return=0.05, volatility=0.12, years=10, seed=3)
    saved = project(value=50_000, expected_return=0.05, volatility=0.12, years=10,
                    monthly_contribution=1_000, seed=3)
    assert saved["terminal"]["p50"] > base["terminal"]["p50"]


def test_partial_year_horizon_captured():
    r = project(value=10_000, expected_return=0.07, volatility=0.1, years=2.5, seed=2)
    assert r["horizon_years"] == 2.5
    assert r["years"][-1] == 2.5  # partial terminal year appended
