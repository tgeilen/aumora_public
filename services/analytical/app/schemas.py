"""Request/response contracts for the analytical service.

The valuation endpoint consumes the look-through securities from a Portfolio
Snapshot (see Rails app/services/portfolio_snapshot.rb). It deliberately accepts
only the slice it needs rather than the full snapshot, keeping the service
decoupled from the snapshot's overall shape.
"""

from typing import Literal

from pydantic import BaseModel, Field


class SecurityInput(BaseModel):
    identifier: str
    name: str | None = None
    security_type: str | None = None
    sector: str | None = None
    # Fraction of the *whole* portfolio (look_through.securities[].weight).
    weight: float = 0.0
    # Absolute look-through value in USD (look_through.securities[].value).
    value: float = 0.0


class InstrumentFundamentalsRequest(BaseModel):
    """One instrument for the agent's fundamentals lookup. `yahoo_ticker` wins
    when Core already knows it (ETFs, priced assets); otherwise `identifier` is
    resolved like the valuation path (mapping table, then ticker patterns)."""

    identifier: str
    security_type: str | None = None
    yahoo_ticker: str | None = None
    name: str | None = None  # confirms a foreign listing's SEC match (insights)


class InstrumentFundamentalsBatchRequest(BaseModel):
    instruments: list[InstrumentFundamentalsRequest] = Field(..., min_length=1, max_length=8)


class InsightsRequest(BaseModel):
    instruments: list[InstrumentFundamentalsRequest] = Field(..., min_length=1, max_length=5)


class FinancialsRequest(BaseModel):
    identifier: str
    name: str | None = None  # used to confirm a foreign listing's SEC match
    security_type: str | None = None
    yahoo_ticker: str | None = None
    frequency: Literal["annual", "quarterly"] = "annual"
    periods: int = Field(5, ge=1, le=15)
    source: Literal["auto", "sec", "yahoo"] = "auto"


class ValuationRequest(BaseModel):
    securities: list[SecurityInput] = Field(default_factory=list)
    # Enrich every equity at/above this fraction of the total portfolio
    # (default 0.001 == 10 bps). Sub-threshold positions can't move a weighted
    # metric, so skipping them is free analytically and keeps the live fetch bounded.
    min_weight: float = 0.001
    # Hard safety cap on how many holdings to fetch live, for pathologically broad
    # portfolios that still have hundreds of names above the threshold.
    max_holdings: int = 200


class MetricValue(BaseModel):
    value: float | None
    # Fraction of total portfolio weight this metric actually reflects.
    coverage: float
    # Number of securities contributing to this metric.
    n: int


class UniverseStats(BaseModel):
    securities_total: int
    equity_total: int
    equity_considered: int  # equities at/above the weight threshold that we enriched
    min_weight_threshold: float
    capped: bool  # True if max_holdings limited the considered set
    equity_weight: float
    resolved: int
    resolved_weight: float
    unresolved_sample: list[str]


class SectorSecurity(BaseModel):
    identifier: str
    name: str | None = None
    weight: float
    value: float  # USD
    pe: float | None = None
    pb: float | None = None


class SectorBreakdownRow(BaseModel):
    sector: str
    equity_weight: float
    value: float  # total USD value of the sector across all equities
    pe: MetricValue
    pb: MetricValue
    securities: list[SectorSecurity]


class MarketCapDistribution(BaseModel):
    large_cap_weight: float   # portfolio weight in >$10B names
    mid_cap_weight: float     # portfolio weight in $2B–$10B names
    small_cap_weight: float   # portfolio weight in <$2B names
    covered_weight: float     # equity weight with market_cap data


class ValuationResponse(BaseModel):
    source: str
    as_of: str
    metrics: dict[str, MetricValue]
    universe: UniverseStats
    sector_breakdown: list[SectorBreakdownRow]
    market_cap: MarketCapDistribution


class ProjectionRequest(BaseModel):
    # Monte Carlo wealth projection inputs (Rails derives value/volatility from
    # the portfolio; expected_return defaults conservatively, overridable).
    value: float = Field(ge=0.0)
    expected_return: float = 0.07
    volatility: float = Field(default=0.15, ge=0.0)
    years: float = Field(ge=0.0)
    monthly_contribution: float = Field(default=0.0, ge=0.0)
    goal: float | None = None
    n_sims: int = Field(default=10_000, ge=1_000, le=50_000)
    seed: int | None = 42


class RefreshRequest(BaseModel):
    securities: list[SecurityInput] = Field(default_factory=list)
    passes: int = Field(default=3, ge=1, le=5)


class RefreshResponse(BaseModel):
    resolved: int
    tickers_attempted: int
    unresolved_sample: list[str]
    passes_run: int


class NameResolutionAsset(BaseModel):
    identifier: str
    name: str
    country: str | None = None
    security_type: str | None = None


class NameResolutionRequest(BaseModel):
    assets: list[NameResolutionAsset] = Field(default_factory=list)
    min_score: float = Field(default=0.75, ge=0.0, le=1.0)
    batch_size: int = Field(default=15, ge=1, le=50)
    batch_delay: float = Field(default=1.5, ge=0.0)
    skip_existing: bool = True


class NameResolutionResult(BaseModel):
    identifier: str
    yahoo_ticker: str
    isin: str | None
    matched_name: str
    similarity_score: float


class NameResolutionResponse(BaseModel):
    resolved: int
    skipped: int
    failed: int
    results: list[NameResolutionResult]


# --- Risk metrics -----------------------------------------------------------
# The risk endpoint measures the portfolio "as it stands now": current weights
# held constant and replayed through history (purchase dates are ignored). Rails
# assembles the price series from its data clients; this service does the stats.


class RiskPosition(BaseModel):
    identifier: str
    name: str | None = None
    # Current portfolio weight (current_value / total_value). Renormalized over
    # positions that actually have price history; the gap is reported as coverage.
    weight: float
    # Daily closing prices keyed by ISO date ("YYYY-MM-DD"). USD.
    series: dict[str, float] = Field(default_factory=dict)


class RiskRequest(BaseModel):
    positions: list[RiskPosition] = Field(default_factory=list)
    # Benchmark daily closes keyed by ISO date. Its calendar defines the dates
    # positions are aligned onto (forward-filled across calendar mismatches).
    benchmark_series: dict[str, float] = Field(default_factory=dict)
    benchmark_name: str = "MSCI ACWI"
    # Annual risk-free rate for Sharpe/Sortino (e.g. 0.04 == 4%).
    risk_free_rate: float = Field(default=0.04, ge=0.0, le=1.0)
    # Lookback windows in years.
    windows: list[int] = Field(default_factory=lambda: [1, 3])


class WindowRisk(BaseModel):
    window_years: int
    days_used: int
    annualized_return: float | None = None
    volatility: float | None = None
    beta: float | None = None
    correlation: float | None = None
    r_squared: float | None = None
    sharpe: float | None = None
    sortino: float | None = None
    max_drawdown: float | None = None
    current_drawdown: float | None = None
    var_95: float | None = None  # 1-day historical, expressed as a positive loss
    var_99: float | None = None
    es_95: float | None = None
    es_99: float | None = None


class RiskCoverage(BaseModel):
    positions_total: int
    positions_covered: int
    weight_covered: float  # fraction of total portfolio weight with usable history
    benchmark_days: int


class ScatterPoint(BaseModel):
    volatility: float
    annualized_return: float


class InstrumentPoint(ScatterPoint):
    identifier: str
    name: str | None = None
    weight: float


class FrontierPoint(BaseModel):
    volatility: float
    ret: float
    sharpe: float


class Frontier(BaseModel):
    cloud: list[FrontierPoint]
    curve: list[FrontierPoint] = []   # analytic long-only efficient frontier
    max_sharpe: FrontierPoint
    min_variance: FrontierPoint


class RiskCharts(BaseModel):
    window_years: int
    risk_free_rate: float
    # Markowitz risk–return scatter
    instruments: list[InstrumentPoint]
    portfolio: ScatterPoint
    benchmark: ScatterPoint | None = None
    frontier: Frontier | None = None
    # Return-correlation heatmap of held instruments
    correlation_labels: list[str]
    correlation_matrix: list[list[float]]
    # Aligned time series (indexed to 100 where applicable)
    dates: list[str]
    cumulative_portfolio: list[float]
    cumulative_benchmark: list[float] | None = None
    drawdown: list[float]
    daily_returns: list[float]


class RiskAttributionPosition(BaseModel):
    identifier: str
    name: str | None = None
    weight: float                      # covered-normalized weight (sums to 1)
    volatility: float                  # standalone annualized vol
    correlation_to_portfolio: float
    marginal_contribution: float       # ∂σ_p/∂w_i
    risk_contribution: float           # w_i · marginal; sums to portfolio_volatility
    percent_of_risk: float             # share of total risk; sums to 1
    risk_to_weight: float | None = None  # percent_of_risk / weight (>1 = punches above weight)


class RiskAttribution(BaseModel):
    window_years: int
    portfolio_volatility: float        # √(w'Σw), instrument-covariance based
    weighted_avg_volatility: float     # Σ w_i σ_i (undiversified)
    diversification_ratio: float | None = None
    weight_covered: float
    positions: list[RiskAttributionPosition]


class RiskResponse(BaseModel):
    as_of: str
    benchmark: str
    risk_free_rate: float
    coverage: RiskCoverage
    windows: list[WindowRisk]
    attribution: RiskAttribution | None = None
    charts: RiskCharts | None = None
