"""Returns-based portfolio risk metrics.

Method (decided in design): measure the portfolio *as it stands now* — current
weights held constant and replayed through history. Purchase dates are ignored
(they're unreliable), so this is a fixed-weight, daily-rebalanced return series:

    r_p,t = Σ wᵢ · rᵢ,t          wᵢ = current weight, renormalized over covered names

The benchmark's trading calendar defines the master date axis; each position's
price is forward-filled onto it to absorb calendar mismatches (e.g. US vs EU
holidays). Coverage — the share of portfolio weight with usable history — is
always reported, so a metric built from part of the book is never mistaken for
the whole.

Everything here is pure numpy over plain dict inputs: no network, no pandas, so
the unit tests run fast and offline.
"""

from datetime import UTC, datetime

import numpy as np

TRADING_DAYS = 252
_MIN_DAYS = 30  # below this a window is too short to report a stable metric

# Daily-return winsorization (data-glitch defense). A single bad price tick — a
# quote that momentarily jumps ~50× and reverts — produces a pair of enormous
# daily returns that inflate an instrument's vol to thousands of percent, blow
# out the covariance matrix, and push the whole Monte-Carlo cloud to absurd risk.
_WINSOR_K = 10.0    # robust-sigma multiplier for the clip fence
_WINSOR_MIN = 0.15  # never clip a daily move smaller than ±15% (keep real crashes)
_WINSOR_MAX = 1.0   # absolute hard cap: no |daily return| beyond ±100% survives


def _ffill_onto(master_dates: list[str], series: dict[str, float]) -> np.ndarray:
    """Forward-fill a date→price map onto the master date axis. Entries before the
    series' first observation stay NaN."""
    out = np.full(len(master_dates), np.nan)
    last = np.nan
    for i, d in enumerate(master_dates):
        if d in series:
            last = series[d]
        out[i] = last
    return out


def _simple_returns(prices: np.ndarray) -> np.ndarray:
    return prices[1:] / prices[:-1] - 1.0


def _winsorize(r: np.ndarray) -> np.ndarray:
    """Clip data-glitch daily returns to a robust fence before they wreck the
    statistics. The fence is median ± K·(1.4826·MAD), floored at a generous ±15%
    so genuine crash/rally days survive, and hard-capped at ±100%. Clean series
    are untouched; only true glitches get pulled in (see _WINSOR_* notes above)."""
    if r.size == 0:
        return r
    med = float(np.median(r))
    mad = float(np.median(np.abs(r - med)))
    sigma = 1.4826 * mad
    fence = max(_WINSOR_K * sigma, _WINSOR_MIN)
    lo = max(med - fence, -_WINSOR_MAX)
    hi = min(med + fence, _WINSOR_MAX)
    return np.clip(r, lo, hi)


def _ann_vol(r: np.ndarray) -> float:
    return float(np.std(r, ddof=1) * np.sqrt(TRADING_DAYS))


def _ann_return(r: np.ndarray) -> float:
    return float(np.prod(1.0 + r) ** (TRADING_DAYS / r.size) - 1.0)


def _assemble(positions, master_dates):
    """Build the fixed-weight return series plus the per-instrument return matrix.

    Returns None if nothing is covered, otherwise a dict with:
      dates        — return dates (master_dates[start+1:])
      start        — index into master_dates where the common history begins
      portfolio    — (L,) weighted daily returns
      ids          — covered instrument identifiers
      weights      — covered raw portfolio weights (fraction of whole book)
      returns      — (n_instruments, L) per-instrument daily returns
      covered, weight_covered
    """
    priced = []  # (identifier, name, raw_weight, ffilled_prices, first_valid_idx)
    for p in positions:
        if not p.series:
            continue
        arr = _ffill_onto(master_dates, p.series)
        valid = np.where(~np.isnan(arr))[0]
        if valid.size == 0:
            continue
        name = getattr(p, "name", None)
        priced.append((p.identifier, name, max(p.weight, 0.0), arr, int(valid[0])))

    if not priced:
        return None
    weight_covered = sum(w for _, _, w, _, _ in priced)
    if weight_covered <= 0:
        return None

    # Portfolio history starts where the last-arriving covered instrument begins.
    start = max(first for _, _, _, _, first in priced)
    if start >= len(master_dates) - 1:
        return None

    raw_weights = np.array([w for _, _, w, _, _ in priced])
    # Winsorize per instrument so a single bad price tick can't dominate vol, the
    # covariance/cloud, the drawdown, or the daily-return distribution downstream.
    rows = [_winsorize(_simple_returns(arr[start:])) for _, _, _, arr, _ in priced]
    returns = np.vstack(rows)  # (n, L)
    portfolio = (raw_weights / weight_covered) @ returns

    return {
        "dates": master_dates[start + 1:],
        "start": start,
        "portfolio": portfolio,
        "ids": [pid for pid, _, _, _, _ in priced],
        "names": [name for _, name, _, _, _ in priced],
        "weights": raw_weights,
        "returns": returns,
        "covered": len(priced),
        "weight_covered": weight_covered,
    }


def _project_simplex(v: np.ndarray) -> np.ndarray:
    """Euclidean projection of v onto the probability simplex {w ≥ 0, Σw = 1}
    (Wang & Carreira-Perpiñán, 2013) — the long-only constraint set."""
    u = np.sort(v)[::-1]
    css = np.cumsum(u) - 1.0
    rho = np.nonzero(u - css / np.arange(1, v.size + 1) > 0)[0][-1]
    theta = css[rho] / (rho + 1.0)
    return np.maximum(v - theta, 0.0)


def _efficient_frontier_curve(mu: np.ndarray, cov: np.ndarray, rf: float,
                              n_points: int = 40, iters: int = 400) -> list[dict]:
    """Long-only Markowitz efficient frontier as a *curve*, computed by sweeping a
    risk-aversion λ and solving  max  wᵀμ − λ·wᵀΣw  s.t. w ≥ 0, Σw = 1  for each.
    Each sub-problem is a concave QP over the simplex, solved by projected-gradient
    ascent (warm-started along the sweep) — pure numpy, no QP-solver dependency.
    Returns efficient (vol, ret, sharpe) points sorted by volatility."""
    n = mu.size
    lipschitz = float(np.linalg.eigvalsh(cov).max()) or 1.0   # ∇ of the quadratic
    w = np.full(n, 1.0 / n)
    raw: list[tuple[float, float]] = []
    for lam in np.logspace(-2.0, 4.0, n_points):              # low λ → return; high λ → min-var
        eta = 1.0 / (2.0 * lam * lipschitz + 1e-9)
        for _ in range(iters):
            w = _project_simplex(w + eta * (mu - 2.0 * lam * (cov @ w)))
        raw.append((float(np.sqrt(max(w @ cov @ w, 0.0))), float(w @ mu)))

    # Pin the true endpoints the λ-sweep only approaches: the max-return corner
    # (100% in the highest-µ asset) and the global min-variance long-only mix.
    imax = int(np.argmax(mu))
    raw.append((float(np.sqrt(max(cov[imax, imax], 0.0))), float(mu[imax])))

    # Upper envelope: sort by vol, keep running-max return → the efficient branch.
    raw.sort(key=lambda p: p[0])
    curve: list[dict] = []
    best = -np.inf
    for vol, ret in raw:
        if ret > best + 1e-9:
            best = ret
            curve.append({
                "volatility": round(vol, 4),
                "ret": round(ret, 4),
                "sharpe": round((ret - rf) / vol, 3) if vol > 0 else 0.0,
            })
    return curve


def _frontier(returns: np.ndarray, rf: float, n_samples: int = 2000) -> dict | None:
    """Markowitz risk-return geometry for the held instruments. Returns three
    things: the analytically computed long-only **efficient frontier curve**, a
    faint **Monte-Carlo cloud** of random long-only weightings (the achievable
    region behind the curve), and the **min-variance** / **max-Sharpe** anchors —
    taken from the curve so the markers sit exactly on the frontier line."""
    n_inst, n_days = returns.shape
    if n_inst < 2 or n_days < _MIN_DAYS:
        return None

    mu = returns.mean(axis=1) * TRADING_DAYS                  # (n,)
    cov = np.cov(returns, ddof=1) * TRADING_DAYS              # (n, n)

    # Random long-only weightings for the achievable-region cloud. We blend three
    # Dirichlet concentration levels so the cloud fills from the diversified centre
    # (α=1, uniform on the simplex) out to concentrated, single-name-heavy mixes
    # (α=0.2). Plain uniform sampling over many assets collapses to a tight blob
    # near equal weight and hides how far the region really extends toward the
    # high-vol / high-return corners.
    rng = np.random.default_rng(42)
    per = n_samples // 3
    W = np.vstack([
        rng.dirichlet(np.full(n_inst, alpha), size=size)
        for alpha, size in ((0.2, per), (0.6, per), (1.0, n_samples - 2 * per))
    ])
    rets = W @ mu                                             # (s,)
    var = np.einsum("ij,jk,ik->i", W, cov, W)                # (s,)
    vols = np.sqrt(np.clip(var, 0.0, None))
    sharpe = np.where(vols > 0, (rets - rf) / vols, 0.0)

    def point(i: int) -> dict:
        return {
            "volatility": round(float(vols[i]), 4),
            "ret": round(float(rets[i]), 4),
            "sharpe": round(float(sharpe[i]), 3),
        }

    cloud = [
        {"volatility": round(float(v), 4), "ret": round(float(r), 4), "sharpe": round(float(s), 3)}
        for v, r, s in zip(vols, rets, sharpe, strict=True)
    ]
    curve = _efficient_frontier_curve(mu, cov, rf)
    # Anchor the markers on the analytic curve (fall back to the cloud if empty).
    min_variance = curve[0] if curve else point(int(np.argmin(vols)))
    max_sharpe = max(curve, key=lambda p: p["sharpe"]) if curve else point(int(np.argmax(sharpe)))
    return {
        "cloud": cloud,
        "curve": curve,
        "max_sharpe": max_sharpe,
        "min_variance": min_variance,
    }


def _charts(asm: dict, bench_returns: np.ndarray | None, rf: float, ref_days: int) -> dict | None:
    """Chart-ready arrays over the reference window (the largest requested window
    with data): instrument scatter, Monte-Carlo frontier, return correlations,
    indexed cumulative & drawdown series, and the daily-return distribution."""
    rp = asm["portfolio"][-ref_days:]
    if rp.size < _MIN_DAYS:
        return None

    inst_returns = asm["returns"][:, -ref_days:]          # (n, L)
    dates = asm["dates"][-ref_days:]
    rb = bench_returns[-ref_days:] if bench_returns is not None else None

    # Instrument scatter points
    instruments = [
        {
            "identifier": ident,
            "name": name,
            "weight": round(float(w), 4),
            "volatility": round(_ann_vol(inst_returns[i]), 4),
            "annualized_return": round(_ann_return(inst_returns[i]), 4),
        }
        for i, (ident, name, w) in enumerate(
            zip(asm["ids"], asm["names"], asm["weights"], strict=True)
        )
    ]

    # Return-correlation matrix
    corr_labels: list[str] = []
    corr_matrix: list[list[float]] = []
    if inst_returns.shape[0] >= 2:
        corr = np.nan_to_num(np.corrcoef(inst_returns))
        corr_labels = list(asm["ids"])
        corr_matrix = [[round(float(x), 3) for x in row] for row in np.atleast_2d(corr)]

    # Indexed cumulative growth (start = 100) + drawdown
    wealth_p = 100.0 * np.cumprod(1.0 + rp)
    wealth_p = wealth_p / wealth_p[0] * 100.0
    peak = np.maximum.accumulate(wealth_p)
    drawdown = wealth_p / peak - 1.0

    cum_bench = None
    if rb is not None and rb.size == rp.size:
        wealth_b = 100.0 * np.cumprod(1.0 + rb)
        cum_bench = [round(float(x), 2) for x in (wealth_b / wealth_b[0] * 100.0)]

    return {
        "window_years": max(1, round(ref_days / TRADING_DAYS)),
        "risk_free_rate": rf,
        "instruments": instruments,
        "portfolio": {
            "volatility": round(_ann_vol(rp), 4),
            "annualized_return": round(_ann_return(rp), 4),
        },
        "benchmark": (
            {"volatility": round(_ann_vol(rb), 4), "annualized_return": round(_ann_return(rb), 4)}
            if rb is not None and rb.size >= _MIN_DAYS else None
        ),
        "frontier": _frontier(inst_returns, rf),
        "correlation_labels": corr_labels,
        "correlation_matrix": corr_matrix,
        "dates": dates,
        "cumulative_portfolio": [round(float(x), 2) for x in wealth_p],
        "cumulative_benchmark": cum_bench,
        "drawdown": [round(float(x), 4) for x in drawdown],
        "daily_returns": [round(float(x), 5) for x in rp],
    }


def _attribution(asm: dict, ref_days: int) -> dict | None:
    """Decompose portfolio volatility into each instrument's contribution.

    Euler/risk-contribution decomposition over the instrument covariance matrix
    (the same returns the scatter and frontier use). With normalized weights w,
    annualized covariance Σ, and σ_p = √(w'Σw):

      marginal_i      = (Σw)_i / σ_p          sensitivity of σ_p to weight i
      contribution_i  = w_i · marginal_i       Σ_i contribution_i = σ_p  (exact)
      percent_i       = contribution_i / σ_p   Σ_i percent_i = 1

    This is why a 25% Apple position can drive far more than 25% of risk: a name
    that is both heavy and highly correlated with the book carries extra risk that
    diversification does not offset. The diversification ratio (weighted-average
    standalone vol ÷ portfolio vol) quantifies how much the blend saves overall.
    """
    rp = asm["portfolio"][-ref_days:]
    if rp.size < _MIN_DAYS:
        return None

    inst_returns = asm["returns"][:, -ref_days:]  # (n, L)
    n = inst_returns.shape[0]
    raw_weights = np.asarray(asm["weights"], dtype=float)
    weight_covered = asm["weight_covered"]
    # Renormalize over covered names so weights sum to 1 — this is exactly the
    # weighting that built asm["portfolio"], so σ_p below matches its volatility.
    w = raw_weights / weight_covered

    cov = np.atleast_2d(np.cov(inst_returns, ddof=1)) * TRADING_DAYS  # (n, n)
    sigma_i = np.sqrt(np.clip(np.diag(cov), 0.0, None))               # standalone vols
    cov_w = cov @ w
    var_p = float(w @ cov_w)
    sigma_p = float(np.sqrt(var_p)) if var_p > 0 else 0.0
    if sigma_p <= 0:
        return None

    marginal = cov_w / sigma_p
    contribution = w * marginal           # sums to sigma_p
    percent = contribution / sigma_p      # sums to 1
    # Each instrument's correlation with the whole portfolio.
    corr_port = np.divide(cov_w, sigma_i * sigma_p,
                          out=np.zeros(n), where=(sigma_i > 0))

    weighted_avg_vol = float(w @ sigma_i)
    div_ratio = weighted_avg_vol / sigma_p if sigma_p > 0 else None

    positions = sorted(
        (
            {
                "identifier": ident,
                "name": name,
                "weight": round(float(w[i]), 4),
                "volatility": round(float(sigma_i[i]), 4),
                "correlation_to_portfolio": round(float(corr_port[i]), 3),
                "marginal_contribution": round(float(marginal[i]), 4),
                "risk_contribution": round(float(contribution[i]), 4),
                "percent_of_risk": round(float(percent[i]), 4),
                # How much more (or less) of the risk than the capital: >1 means the
                # position punches above its weight in risk terms.
                "risk_to_weight": round(float(percent[i] / w[i]), 2) if w[i] > 0 else None,
            }
            for i, (ident, name) in enumerate(zip(asm["ids"], asm["names"], strict=True))
        ),
        key=lambda r: r["percent_of_risk"],
        reverse=True,
    )

    return {
        "window_years": max(1, round(ref_days / TRADING_DAYS)),
        "portfolio_volatility": round(sigma_p, 4),
        "weighted_avg_volatility": round(weighted_avg_vol, 4),
        "diversification_ratio": round(div_ratio, 3) if div_ratio is not None else None,
        "weight_covered": round(weight_covered, 4),
        "positions": positions,
    }


def _window_metrics(rp: np.ndarray, rb: np.ndarray, rf_annual: float, years: int) -> dict:
    n = rp.size
    out: dict = {"window_years": years, "days_used": int(n)}
    null_fields = (
        "annualized_return", "volatility", "beta", "correlation", "r_squared",
        "sharpe", "sortino", "max_drawdown", "current_drawdown",
        "var_95", "var_99", "es_95", "es_99",
    )
    for f in null_fields:
        out[f] = None
    if n < _MIN_DAYS:
        return out

    rf_daily = rf_annual / TRADING_DAYS
    mean_daily = float(np.mean(rp))
    vol = float(np.std(rp, ddof=1) * np.sqrt(TRADING_DAYS))

    out["annualized_return"] = round(float(np.prod(1.0 + rp) ** (TRADING_DAYS / n) - 1.0), 4)
    out["volatility"] = round(vol, 4)

    ann_excess = mean_daily * TRADING_DAYS - rf_annual
    if vol > 0:
        out["sharpe"] = round(ann_excess / vol, 3)

    # Beta / correlation vs benchmark (raw daily returns)
    if rb is not None and rb.size == n:
        var_b = float(np.var(rb, ddof=1))
        if var_b > 0:
            cov = float(np.cov(rp, rb, ddof=1)[0, 1])
            out["beta"] = round(cov / var_b, 3)
        sd_p, sd_b = np.std(rp, ddof=1), np.std(rb, ddof=1)
        if sd_p > 0 and sd_b > 0:
            corr = float(np.corrcoef(rp, rb)[0, 1])
            out["correlation"] = round(corr, 3)
            out["r_squared"] = round(corr * corr, 3)

    # Sortino — downside deviation below the risk-free MAR
    downside = np.minimum(rp - rf_daily, 0.0)
    dd = float(np.sqrt(np.mean(downside**2)) * np.sqrt(TRADING_DAYS))
    if dd > 0:
        out["sortino"] = round(ann_excess / dd, 3)

    # Drawdowns from the cumulative wealth curve
    cum = np.cumprod(1.0 + rp)
    peak = np.maximum.accumulate(cum)
    dd_series = cum / peak - 1.0
    out["max_drawdown"] = round(float(dd_series.min()), 4)
    out["current_drawdown"] = round(float(dd_series[-1]), 4)

    # Historical 1-day VaR / Expected Shortfall (loss as a positive number)
    for level, tag in ((0.05, "95"), (0.01, "99")):
        q = float(np.quantile(rp, level))
        out[f"var_{tag}"] = round(-q, 4)
        tail = rp[rp <= q]
        out[f"es_{tag}"] = round(float(-tail.mean()), 4) if tail.size else round(-q, 4)

    return out


def compute_risk(
    positions,
    benchmark_series: dict[str, float],
    benchmark_name: str = "MSCI ACWI",
    risk_free_rate: float = 0.04,
    windows: list[int] | None = None,
) -> dict:
    windows = windows or [1, 3]
    master_dates = sorted(benchmark_series.keys())
    asm = _assemble(positions, master_dates)

    portfolio_returns = asm["portfolio"] if asm else None
    covered = asm["covered"] if asm else 0
    weight_covered = asm["weight_covered"] if asm else 0.0

    # Benchmark returns aligned to the same slice as the portfolio returns.
    bench_returns = None
    if asm is not None:
        bench_prices = _ffill_onto(master_dates, benchmark_series)[asm["start"]:]
        bench_returns = _simple_returns(bench_prices)

    window_results = []
    for years in windows:
        if portfolio_returns is None:
            window_results.append(_window_metrics(np.array([]), None, risk_free_rate, years))
            continue
        n = years * TRADING_DAYS
        rp = portfolio_returns[-n:]
        rb = bench_returns[-n:] if bench_returns is not None else None
        window_results.append(_window_metrics(rp, rb, risk_free_rate, years))

    # Charts and risk attribution over the largest requested window that has data.
    charts = None
    attribution = None
    if asm is not None:
        ref_days = min(max(windows) * TRADING_DAYS, portfolio_returns.size)
        charts = _charts(asm, bench_returns, risk_free_rate, ref_days)
        attribution = _attribution(asm, ref_days)

    return {
        "as_of": datetime.now(UTC).isoformat(),
        "benchmark": benchmark_name,
        "risk_free_rate": risk_free_rate,
        "coverage": {
            "positions_total": len(positions),
            "positions_covered": covered,
            "weight_covered": round(weight_covered, 4),
            "benchmark_days": len(master_dates),
        },
        "windows": window_results,
        "attribution": attribution,
        "charts": charts,
    }
