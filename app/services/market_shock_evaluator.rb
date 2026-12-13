# MarketShockEvaluator — instantaneous market-shock scenarios (ROADMAP.md M5, Phase B).
#
# Applies % price moves to securities, sectors, or ETFs and revalues the portfolio
# *as it stands now* — deterministic, no market model: "if tech fell 15% today,
# here is the exposure shift." It reuses the same look-through engine and emits the
# same diff/view shape as ScenarioEvaluator, so the AI narrates it and the frontend
# charts it with the identical machinery (VISION.md §6.1).
#
# Propagation:
#   - ETF shock      → scale that ETF position's price, then re-run look-through
#                      (its NAV and every constituent's via-ETF exposure scale).
#   - security shock → scale that security's resolved look-through exposure.
#   - sector shock   → scale every resolved security in that sector.
# Totals use the *full* portfolio value (the unresolved tail is left unshocked and
# constant), so weights stay consistent with the snapshot; coverage is reported.
#
# A shock is `{ target: "security"|"sector"|"etf", ref:, pct: }` where pct is a
# percentage (-15 = −15%). Most-specific wins: a security shock overrides a sector
# shock for the same name; an ETF shock and a sector shock compound.
class MarketShockEvaluator
  MAX_CANDIDATES = 5

  # `changes` (optional) are position mutations (buy/sell/resize/replace) applied
  # *before* the shock, so the shock runs on an adjusted/hypothetical portfolio —
  # e.g. "restructure into broad ETFs, then shock tech −20%".
  def initialize(portfolio, shocks, changes: [], currency: "USD", rate: 1.0)
    @portfolio = portfolio
    @shocks = Array(shocks)
    @changes = Array(changes)
    @currency = currency
    @rate = rate.to_f
    @resolution = []
  end

  def call
    base_etf   = etf_positions
    base_asset = asset_positions

    # Apply position changes first; the shock then revalues the adjusted book.
    if @changes.any?
      mutator = PositionMutator.new(base_etf, base_asset).apply_all(@changes)
      base_etf = mutator.etf_positions
      base_asset = mutator.asset_positions
      @resolution.concat(mutator.resolution)
    end

    base_exposure = LookThroughEngine.new(etf_positions: base_etf, asset_positions: base_asset).exposure
    @asset_index = build_asset_index(base_exposure[:securities])
    base_secs = decorate(base_exposure[:securities])

    resolve_shocks!(base_secs)

    # Stage 1 — ETF shocks scale the ETF position price; re-run the engine so each
    # constituent's via-ETF exposure (and the ETF's NAV) reflects the move.
    stage1_exposure =
      if @etf_mult.empty?
        base_exposure
      else
        shocked_etf = base_etf.map do |p|
          mult = @etf_mult[p.etf.id]
          mult ? ScenarioEvaluator::EtfPosition.new(etf: p.etf, shares: p.shares, price: p.price * mult) : p
        end
        LookThroughEngine.new(etf_positions: shocked_etf, asset_positions: base_asset).exposure
      end

    # Stage 2 — security/sector shocks scale individual securities' exposure. Only
    # resolved securities move; the change flows into the new total.
    stage1_total = stage1_exposure[:total_portfolio_value].to_f
    delta = 0.0
    scenario_secs = decorate(stage1_exposure[:securities]).map do |s|
      mult = @security_mult[s[:identifier]] || @sector_mult[s[:sector]&.downcase] || 1.0
      shocked = s[:raw_value] * mult
      delta += shocked - s[:raw_value]
      s.merge(raw_value: shocked)
    end
    scenario_total = stage1_total + delta

    base_view     = build_view(base_secs, base_exposure[:total_portfolio_value].to_f)
    scenario_view = build_view(scenario_secs, scenario_total)

    {
      currency:         @currency,
      base:             base_view,
      scenario:         scenario_view,
      diff:             SnapshotDiff.new(base_view, scenario_view).to_h,
      position_returns: position_returns(base_etf, base_asset),
      resolution:       @resolution
    }
  end

  private

  def etf_positions
    @portfolio.portfolio_entries.map do |e|
      ScenarioEvaluator::EtfPosition.new(etf: e.etf, shares: e.shares, price: e.current_price)
    end
  end

  def asset_positions
    @portfolio.portfolio_asset_entries.map do |e|
      ScenarioEvaluator::AssetPosition.new(asset: e.asset, shares: e.shares, price: e.current_price)
    end
  end

  # ---- shock resolution ----

  def resolve_shocks!(base_secs)
    @etf_mult = {}
    @security_mult = {}
    @sector_mult = {}
    available_sectors = base_secs.filter_map { |s| s[:sector] }.uniq

    @shocks.each do |raw|
      shock  = raw.transform_keys(&:to_sym)
      target = shock[:target].to_s
      ref    = shock[:ref].to_s.strip
      mult   = 1.0 + (shock[:pct].to_f / 100.0)

      case target
      when "etf"      then resolve_etf_shock(ref, mult)
      when "security" then resolve_security_shock(ref, mult)
      when "sector"   then resolve_sector_shock(ref, mult, available_sectors)
      else log(target, ref, :invalid, detail: "unknown shock target #{target.inspect}")
      end
    end
  end

  def resolve_etf_shock(ref, mult)
    matches = match_etfs(ref)
    return log("etf", ref, :unknown, detail: "no ETF matched #{ref.inspect}") if matches.empty?
    return log("etf", ref, :ambiguous, candidates: matches.first(MAX_CANDIDATES).map { |e| { ticker: e.ticker, name: e.name } }) if matches.size > 1

    @etf_mult[matches.first.id] = mult
    log("etf", ref, :resolved, detail: pct_detail(matches.first.ticker, mult))
  end

  def resolve_security_shock(ref, mult)
    matches = match_assets(ref)
    return log("security", ref, :unknown, detail: "no security matched #{ref.inspect}") if matches.empty?
    return log("security", ref, :ambiguous, candidates: matches.first(MAX_CANDIDATES).map { |a| { identifier: a.identifier, name: a.name } }) if matches.size > 1

    @security_mult[matches.first.identifier] = mult
    log("security", ref, :resolved, detail: pct_detail(matches.first.name, mult))
  end

  def resolve_sector_shock(ref, mult, available)
    match = available.find { |s| s.casecmp?(ref) } || available.find { |s| s.downcase.include?(ref.downcase) }
    if match.nil?
      return log("sector", ref, :unknown, detail: "sector not in portfolio", candidates: available.first(MAX_CANDIDATES))
    end

    @sector_mult[match.downcase] = mult
    log("sector", ref, :resolved, detail: pct_detail(match, mult))
  end

  def match_etfs(ref)
    exact = Etf.where("LOWER(ticker) = ?", ref.downcase).to_a
    exact.any? ? exact : Etf.where("name ILIKE ?", "%#{ref}%").limit(MAX_CANDIDATES + 1).to_a
  end

  def match_assets(ref)
    exact = Asset.where("LOWER(identifier) = ?", ref.downcase).to_a
    exact.any? ? exact : Asset.where("name ILIKE ?", "%#{ref}%").limit(MAX_CANDIDATES + 1).to_a
  end

  # ---- per-position revaluation (what each held position does under the shock) ----

  def position_returns(base_etf, base_asset)
    holdings_by_etf = preload_holdings(base_etf.map(&:etf))

    etf_rows = base_etf.map do |p|
      factor = etf_factor(p.etf, holdings_by_etf[p.etf.id] || [])
      position_row("etf", p.etf.ticker, p.etf.name, p.current_value, p.current_value * factor)
    end

    asset_rows = base_asset.map do |p|
      mult = @security_mult[p.asset.identifier] || @sector_mult[p.asset.industry&.downcase] || 1.0
      position_row("asset", p.asset.identifier, p.asset.name, p.current_value, p.current_value * mult)
    end

    (etf_rows + asset_rows).sort_by { |r| r[:return_pct] } # biggest losers first
  end

  # An ETF's return = its direct shock × the weighted return of its constituents.
  # Only resolved/shocked constituents move; the rest (incl. unresolved weight) hold.
  def etf_factor(etf, holdings)
    internal = holdings.sum do |h|
      asset = h.asset
      mult = @security_mult[asset.identifier] || @sector_mult[asset.industry&.downcase] || 1.0
      h.weight.to_f * (mult - 1.0)
    end
    (@etf_mult[etf.id] || 1.0) * (1.0 + internal)
  end

  def position_row(kind, identifier, name, before, after)
    ret = before.zero? ? 0.0 : (after - before) / before
    { kind: kind, identifier: identifier, name: name,
      value_before: money(before), value_after: money(after), return_pct: ret.round(6) }
  end

  def preload_holdings(etfs)
    ids = etfs.map(&:id).uniq
    return {} if ids.empty?

    dates = {}
    EtfHolding.where(etf_id: ids).group(:etf_id)
              .select("etf_id, MAX(as_of_date) as max_date")
              .each { |r| dates[r.etf_id] = r.max_date }

    EtfHolding.includes(:asset).where(etf_id: ids, as_of_date: dates.values.uniq)
              .group_by(&:etf_id)
              .transform_values { |hs| hs.select { |h| h.as_of_date == dates[h.etf_id] } }
  end

  # ---- views ----

  # Built from the (possibly adjusted) exposure, so newly-bought instruments'
  # constituents resolve to a sector/country too.
  def build_asset_index(securities)
    ids = securities.map { |s| s[:identifier] }.compact.uniq
    ids.empty? ? {} : Asset.where(identifier: ids).index_by(&:identifier)
  end

  def decorate(securities)
    securities.map do |s|
      asset = @asset_index[s[:identifier]]
      {
        identifier: s[:identifier],
        name:       s[:name],
        sector:     asset&.industry,
        country:    asset&.country,
        raw_value:  s[:total_value].to_f
      }
    end
  end

  def build_view(securities, total)
    rows = securities.sort_by { |s| -s[:raw_value] }.map do |s|
      { identifier: s[:identifier], name: s[:name], value: money(s[:raw_value]), weight: weight(s[:raw_value], total) }
    end
    {
      currency:    @currency,
      total_value: money(total),
      positions:   [], # shocks revalue, they don't restructure holdings
      securities:  rows,
      sectors:     group_weights(securities, :sector, total),
      countries:   group_weights(securities, :country, total),
      look_through_coverage: weight(securities.sum { |s| s[:raw_value] }, total)
    }
  end

  def group_weights(securities, key, total)
    securities.each_with_object(Hash.new(0.0)) { |s, h| h[s[key]] += s[:raw_value] if s[key].present? }
              .map { |name, value| { name: name, weight: weight(value, total) } }
              .sort_by { |row| -row[:weight] }
  end

  # ---- helpers ----

  def money(value) = (value.to_f * @rate).round(2)
  def weight(value, total) = total.zero? ? 0.0 : (value.to_f / total).round(6)

  def pct_detail(label, mult)
    pct = ((mult - 1.0) * 100).round(2)
    "#{label} #{pct >= 0 ? '+' : ''}#{pct}%"
  end

  def log(target, ref, status, detail: nil, candidates: nil)
    entry = { target: target, ref: ref, status: status }
    entry[:detail] = detail if detail
    entry[:candidates] = candidates if candidates
    @resolution << entry
    nil
  end
end
