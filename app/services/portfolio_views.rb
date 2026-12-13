# PortfolioViews — the portfolio's computed read models behind the API, each
# read through PortfolioCache. The controller serves them; PortfolioCacheWarmJob
# pre-computes them after price refreshes and ETF syncs, so app requests hit a
# ready result. `force: true` recomputes (and re-caches) from the source.
class PortfolioViews
  # Performance window the apps open with (Overview/Holdings: 1Y).
  def self.default_performance_from = Date.current << 12

  def initialize(portfolio, force: false)
    @portfolio = portfolio
    @force = force
  end

  def holdings_breakdown
    cache.fetch(:holdings_breakdown, force: force) do
      portfolio.holdings_breakdown.slice(:industries, :countries, :stocks)
    end
  end

  def etf_holdings_breakdown
    cache.fetch(:etf_holdings_breakdown, force: force) do
      portfolio.etf_holdings_breakdown.slice(:industries, :countries, :stocks)
    end
  end

  def asset_holdings_breakdown
    cache.fetch(:asset_holdings_breakdown, depends_on: %i[composition prices], force: force) do
      portfolio.asset_holdings_breakdown.slice(:industries, :countries, :stocks)
    end
  end

  def category_members
    cache.fetch(:category_members, force: force) { portfolio.category_members }
  end

  def total_holdings_exposure
    cache.fetch(:total_holdings_exposure, force: force) do
      portfolio.total_holdings_exposure.slice(:securities, :total_portfolio_value)
    end
  end

  # Positions -> biggest look-through companies (Exposure tab's flow chart).
  def look_through_flow(top: 5)
    cache.fetch(:look_through_flow, params: [ top ], force: force) { portfolio.look_through_flow(top: top) }
  end

  def etf_overlap
    cache.fetch(:etf_overlap, force: force) { portfolio.etf_overlap }
  end

  def performance(from: self.class.default_performance_from, to: Date.current)
    PortfolioPerformance.cached(portfolio, from: from, to: to, force: force)
  end

  def valuation
    PortfolioValuation.cached(portfolio, force: force)
  end

  # Full risk result (incl. the Monte-Carlo cloud), cached per *composition*
  # (+ refresh generation): adding/removing a position recomputes, price drift
  # reuses it; the 12h TTL refreshes prices for an unchanged book. force also
  # re-fetches the per-ticker price series.
  def risk
    assembler = PortfolioRiskAssembler.new(portfolio, force: force)
    key = "risk_result:#{portfolio.id}:#{cache.generation}:#{assembler.fingerprint}"
    Rails.cache.fetch(key, expires_in: PortfolioRiskAssembler::CACHE_TTL, force: force) do
      AnalyticalClient.risk(assembler.call).merge("computed_at" => Time.current.utc.iso8601)
    end
  end

  private

  attr_reader :portfolio, :force

  def cache
    @cache ||= PortfolioCache.new(portfolio)
  end
end
