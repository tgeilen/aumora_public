# ScenarioEvaluator — what-if position scenarios (ROADMAP.md M5, Phase A).
#
# Takes a base portfolio + structured mutations (buy / sell / resize / replace),
# applies them to an in-memory virtual position set (via PositionMutator), and
# runs the same LookThroughEngine the real portfolio uses. The result is the base
# view, the scenario view, and a diff — the AI narrates the diff, it never
# computes it (VISION.md §6.1).
class ScenarioEvaluator
  # Reused by MarketShockEvaluator when it builds its starting positions.
  EtfPosition   = PositionMutator::EtfPosition
  AssetPosition = PositionMutator::AssetPosition

  # `currency`/`rate` present monetary output in the user's display currency
  # (rate = USD→currency). The math runs in USD; only the view values are scaled,
  # so weights/concentration (ratios) are unaffected and the diff inherits the
  # currency for free.
  def initialize(portfolio, mutations, currency: "USD", rate: 1.0)
    @portfolio = portfolio
    @mutations = Array(mutations)
    @currency = currency
    @rate = rate.to_f
  end

  def call
    base_etf   = @portfolio.portfolio_entries.map { |e| EtfPosition.new(etf: e.etf, shares: e.shares, price: e.current_price) }
    base_asset = @portfolio.portfolio_asset_entries.map { |e| AssetPosition.new(asset: e.asset, shares: e.shares, price: e.current_price) }

    mutator = PositionMutator.new(base_etf, base_asset).apply_all(@mutations)

    base_view     = view_for(base_etf, base_asset)
    scenario_view = view_for(mutator.etf_positions, mutator.asset_positions)

    {
      currency:   @currency,
      base:       base_view,
      scenario:   scenario_view,
      diff:       SnapshotDiff.new(base_view, scenario_view).to_h,
      resolution: mutator.resolution
    }
  end

  private

  def view_for(etf_positions, asset_positions)
    engine = LookThroughEngine.new(etf_positions: etf_positions, asset_positions: asset_positions)
    exposure  = engine.exposure
    breakdown = engine.breakdown
    total = exposure[:total_portfolio_value].to_f

    # Weights and coverage are computed from USD (ratios, currency-invariant);
    # only the displayed value fields are scaled to the target currency.
    securities = exposure[:securities].map do |s|
      value = s[:total_value].to_f
      { identifier: s[:identifier], name: s[:name], value: money(value), weight: weight(value, total) }
    end.sort_by { |s| -s[:value] }
    resolved_usd = exposure[:securities].sum { |s| s[:total_value].to_f }

    {
      currency:    @currency,
      total_value: money(total),
      positions:   position_rows(etf_positions, asset_positions, total),
      securities:  securities,
      sectors:     sorted_weights(breakdown[:industries]),
      countries:   sorted_weights(breakdown[:countries]),
      look_through_coverage: weight(resolved_usd, total)
    }
  end

  def position_rows(etf_positions, asset_positions, total)
    etfs = etf_positions.map do |p|
      { kind: "etf", identifier: p.etf.ticker, name: p.etf.name,
        shares: p.shares.round(4), value: money(p.current_value), weight: weight(p.current_value, total) }
    end
    assets = asset_positions.map do |p|
      { kind: "asset", identifier: p.asset.identifier, name: p.asset.name,
        shares: p.shares.round(4), value: money(p.current_value), weight: weight(p.current_value, total) }
    end
    (etfs + assets).sort_by { |r| -r[:value] }
  end

  def sorted_weights(hash)
    hash.map { |name, w| { name: name, weight: w.to_f.round(6) } }.sort_by { |r| -r[:weight] }
  end

  def money(value) = (value.to_f * @rate).round(2)
  def weight(value, total) = total.zero? ? 0.0 : (value.to_f / total).round(6)
end
