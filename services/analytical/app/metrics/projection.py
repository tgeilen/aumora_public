"""Monte Carlo wealth projection (ROADMAP.md M5, Phase C).

Probabilistic forward paths for a portfolio toward a goal: simulate monthly
returns ~ N(mu_m, sigma_m), compound, and add an optional monthly contribution.
Reports percentile bands over time (a fan chart), the terminal-wealth
distribution, and the probability of reaching the goal.

The model is intentionally simple and transparent — a fixed expected return and
volatility, normal monthly shocks, no regime changes or fat tails. The expected
return is an *assumption* (Rails defaults it conservatively; the user can
override), never the portfolio's recent run extrapolated forward.
"""

from __future__ import annotations

import math

import numpy as np


def project(
    *,
    value: float,
    expected_return: float,
    volatility: float,
    years: float,
    monthly_contribution: float = 0.0,
    goal: float | None = None,
    n_sims: int = 10_000,
    seed: int | None = 42,
) -> dict:
    value = max(float(value), 0.0)
    years = max(float(years), 0.0)
    months = int(round(years * 12))
    n_sims = int(min(max(n_sims, 1_000), 50_000))
    contribution = max(float(monthly_contribution), 0.0)

    # Year-boundary snapshots of the wealth distribution (start, each full year,
    # and the partial terminal year) — these become the fan chart.
    snapshots: list[tuple[float, np.ndarray]] = [(0.0, np.full(n_sims, value))]

    if months > 0:
        mu_m = (1.0 + expected_return) ** (1.0 / 12.0) - 1.0
        sigma_m = volatility / math.sqrt(12.0)
        rng = np.random.default_rng(seed)
        shocks = rng.normal(mu_m, sigma_m, size=(n_sims, months))

        wealth = np.full(n_sims, value, dtype=float)
        for t in range(months):
            wealth = np.maximum(wealth * (1.0 + shocks[:, t]) + contribution, 0.0)
            if (t + 1) % 12 == 0:
                snapshots.append((float((t + 1) // 12), wealth.copy()))
        if months % 12 != 0:  # capture the partial terminal year
            snapshots.append((round(years, 2), wealth.copy()))

    terminal = snapshots[-1][1]
    levels = [10, 25, 50, 75, 90]
    percentiles = {
        f"p{p}": [round(float(np.percentile(w, p)), 2) for _, w in snapshots] for p in levels
    }
    prob_goal = float((terminal >= goal).mean()) if goal else None

    # Capital actually deployed by each snapshot: the starting value plus every
    # contribution paid in so far. The gap between this and the wealth path is
    # investment growth (so the chart can split "money in" from "returns").
    invested = [round(value + contribution * round(yr * 12), 2) for yr, _ in snapshots]
    total_invested = invested[-1]

    return {
        "horizon_years": round(years, 2),
        "starting_value": round(value, 2),
        "expected_return": round(expected_return, 4),
        "volatility": round(volatility, 4),
        "monthly_contribution": round(contribution, 2),
        "goal": round(float(goal), 2) if goal else None,
        "n_sims": n_sims,
        "years": [yr for yr, _ in snapshots],
        "percentiles": percentiles,
        # Cumulative capital deployed, aligned with `years` (cost basis line).
        "invested": invested,
        "total_invested": total_invested,
        "total_contributions": round(total_invested - round(value, 2), 2),
        "terminal": {
            "p10": round(float(np.percentile(terminal, 10)), 2),
            "p50": round(float(np.percentile(terminal, 50)), 2),
            "p90": round(float(np.percentile(terminal, 90)), 2),
            "mean": round(float(terminal.mean()), 2),
            # Median growth on top of the capital actually put in.
            "median_growth": round(float(np.percentile(terminal, 50)) - total_invested, 2),
        },
        "probability_of_goal": round(prob_goal, 4) if prob_goal is not None else None,
    }
