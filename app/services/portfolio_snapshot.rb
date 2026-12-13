# PortfolioSnapshot — the canonical structured view of a portfolio.
#
# This is the interchange contract described in ARCHITECTURE_TARGET.md §3 and
# ROADMAP.md M1: a single object that downstream analytical/AI services consume
# instead of reaching into the relational spine themselves.
#
# It deliberately *reuses* the existing look-through exposure engine on Portfolio
# (`total_holdings_exposure`, `holdings_breakdown`) — the engine computes, this
# object only assembles and annotates. No new portfolio math lives here.
#
# Forward-compatibility (M2+): every security row carries an empty `enrichment`
# hash, and `provenance.enrichment` lists attribute categories as "not_loaded".
# The Enrichment service fills these in later without reshaping the contract.
class PortfolioSnapshot
  SCHEMA_VERSION = "1.0"
  BASE_CURRENCY  = "USD"

  # Enrichment categories the snapshot reserves slots for (populated from M2 on).
  ENRICHMENT_CATEGORIES = %i[fundamentals factors esg estimates].freeze

  def initialize(portfolio)
    @portfolio = portfolio
  end

  def to_h
    {
      schema_version: SCHEMA_VERSION,
      generated_at:   Time.current.iso8601,
      base_currency:  BASE_CURRENCY,
      portfolio:      { id: @portfolio.id, name: @portfolio.name },
      totals:         totals,
      positions:      positions,
      look_through:   look_through,
      provenance:     provenance,
      data_quality:   data_quality
    }
  end

  # A condensed view for the AI intelligence service (ROADMAP.md M3). Feeding the
  # full look-through (potentially 1500+ constituents) every turn is wasteful and
  # blows the prompt-cache economics, so the standing context carries only the
  # top look-through holdings plus the sector/country aggregates and totals; the
  # long tail is reachable on demand via tools (slice 2). Reuses to_h — one engine
  # pass, no new math here.
  #
  # `currency`/`rate` present every monetary value in the user's selected display
  # currency (rate = USD→currency multiplier, from ExchangeRate). Weights are
  # ratios and so are currency-invariant. Rails converts here so the AI never does
  # the arithmetic itself — it just reports the figures in `base_currency`.
  def to_ai_context(top_n: 15, top_breakdowns: 12, currency: BASE_CURRENCY, rate: 1.0)
    full = to_h
    top  = full[:look_through][:securities].first(top_n)
    dq   = full[:data_quality]
    money = ->(v) { (v.to_f * rate).round(2) }
    {
      schema_version: full[:schema_version],
      generated_at:   full[:generated_at],
      base_currency:  currency,
      portfolio:      full[:portfolio],
      totals:         full[:totals].merge(
        total_value: money.call(full[:totals][:total_value]),
        etf_value:   money.call(full[:totals][:etf_value]),
        asset_value: money.call(full[:totals][:asset_value])
      ),
      positions: {
        etfs:   full[:positions][:etfs].map { |e| e.slice(:ticker, :name, :value, :weight).merge(value: money.call(e[:value])) },
        assets: full[:positions][:assets].map { |a| a.slice(:identifier, :name, :asset_type, :value, :weight).merge(value: money.call(a[:value])) }
      },
      top_holdings: top.map do |s|
        s.slice(:identifier, :name, :security_type, :sector, :country, :value, :weight).merge(value: money.call(s[:value]))
      end,
      look_through_security_count: full[:totals][:look_through_security_count],
      top_holdings_shown:          top.size,
      # Top exposures only — the long tail of sub-1% sectors/countries is dropped
      # to keep the per-turn payload small (the snapshot is re-sent every turn).
      sectors:      full[:look_through][:sectors].first(top_breakdowns),
      countries:    full[:look_through][:countries].first(top_breakdowns),
      provenance:   full[:provenance],
      # Coverage caveats only — the verbose per-ETF resolved-weight array is omitted
      # (not needed for narration; the AI just needs to know what's missing).
      data_quality: dq.slice(:securities_missing_price, :securities_missing_sector,
                             :securities_missing_country)
    }
  end

  private

  attr_reader :portfolio

  # ---- memoized engine output (computed once, reused below) ----

  def exposure
    @exposure ||= portfolio.total_holdings_exposure
  end

  def breakdown
    @breakdown ||= portfolio.holdings_breakdown
  end

  def total_value
    exposure[:total_portfolio_value].to_f
  end

  # identifier => Asset, for the securities surfaced by the exposure engine.
  def asset_index
    @asset_index ||= begin
      ids = exposure[:securities].map { |s| s[:identifier] }.compact.uniq
      ids.empty? ? {} : Asset.where(identifier: ids).index_by(&:identifier)
    end
  end

  def etf_entries
    @etf_entries ||= portfolio.portfolio_entries.includes(etf: :provider).to_a
  end

  # ---- sections ----

  def totals
    {
      total_value:                total_value.round(2),
      etf_value:                  etf_entries.sum { |e| e.current_value.to_f }.round(2),
      asset_value:                portfolio.portfolio_asset_entries.sum { |e| e.current_value.to_f }.round(2),
      etf_position_count:         etf_entries.size,
      asset_position_count:       portfolio.portfolio_asset_entries.size,
      look_through_security_count: exposure[:securities].size
    }
  end

  def positions
    {
      etfs: etf_entries.map do |e|
        value = e.current_value.to_f
        {
          entry_id:       e.id,
          etf_id:         e.etf_id,
          ticker:         e.etf.ticker,
          name:           e.etf.name,
          shares:         e.shares.to_f,
          price_usd:      e.current_price.to_f,
          value:          value.round(2),
          weight:         weight_of(value),
          purchase_price: e.purchase_price&.to_f,
          purchase_date:  e.purchase_date&.to_s,
          cost_basis:     cost_basis(e)
        }
      end,
      assets: portfolio.portfolio_asset_entries.includes(:asset).map do |e|
        value = e.current_value.to_f
        {
          entry_id:       e.id,
          asset_id:       e.asset_id,
          identifier:     e.asset.identifier,
          name:           e.asset.name,
          asset_type:     e.asset.asset_type,
          shares:         e.shares.to_f,
          price_usd:      e.current_price.to_f,
          value:          value.round(2),
          weight:         weight_of(value),
          purchase_price: e.purchase_price&.to_f,
          purchase_date:  e.purchase_date&.to_s,
          cost_basis:     cost_basis(e)
        }
      end
    }
  end

  def look_through
    {
      securities: exposure[:securities].map { |s| security_row(s) }
                                        .sort_by { |row| -row[:value] },
      sectors:   weighted_list(breakdown[:industries]),
      countries: weighted_list(breakdown[:countries])
    }
  end

  def security_row(security)
    asset = asset_index[security[:identifier]]
    {
      identifier:    security[:identifier],
      name:          security[:name],
      security_type: security[:security_type],
      sector:        asset&.industry,
      country:       asset&.country,
      value:         security[:total_value].to_f.round(2),
      weight:        weight_of(security[:total_value].to_f),
      shares:        security[:total_shares].to_f,
      direct_value:  security[:direct_value].to_f.round(2),
      etf_value:     security[:etf_value].to_f.round(2),
      enrichment:    {} # M2+: fundamentals/factors/esg/estimates land here
    }
  end

  def provenance
    {
      holdings: {
        sources: etf_entries.map { |e| e.etf.provider&.name }.compact.uniq,
        as_of:   holdings_as_of&.to_s
      },
      prices: {
        sources: [ "yahoo_finance", "provider_nav" ],
        as_of:   prices_as_of&.iso8601
      },
      fx: {
        source: "currency_api",
        as_of:  safe_max(ExchangeRate, :updated_at)&.iso8601
      },
      # Reserved for the Enrichment service (ROADMAP M2). "not_loaded" tells the
      # AI layer these attributes are absent rather than zero/unknown.
      enrichment: ENRICHMENT_CATEGORIES.index_with { "not_loaded" }
    }
  end

  # Cheap coverage/quality signals so downstream consumers know what to trust.
  def data_quality
    securities = exposure[:securities]
    {
      etf_weight_coverage:       etf_weight_coverage,
      securities_missing_price:  securities.count { |s| asset_index[s[:identifier]]&.price_usd.to_f.zero? },
      securities_missing_sector: securities.count { |s| asset_index[s[:identifier]]&.industry.blank? },
      securities_missing_country: securities.count { |s| asset_index[s[:identifier]]&.country.blank? }
    }
  end

  # Per-ETF fraction of weight resolved at its latest holdings date. A value well
  # below 1.0 means the look-through for that ETF is incomplete.
  def etf_weight_coverage
    return [] if etf_entries.empty?

    etf_ids     = etf_entries.map(&:etf_id)
    latest_date = EtfHolding.where(etf_id: etf_ids).group(:etf_id).maximum(:as_of_date)

    etf_entries.map do |e|
      date     = latest_date[e.etf_id]
      resolved = date ? EtfHolding.where(etf_id: e.etf_id, as_of_date: date).sum(:weight).to_f : 0.0
      { etf_id: e.etf_id, ticker: e.etf.ticker, resolved_weight: resolved.round(4) }
    end
  end

  # ---- helpers ----

  def weight_of(value)
    total_value.zero? ? 0.0 : (value.to_f / total_value).round(6)
  end

  def cost_basis(entry)
    return nil if entry.purchase_price.blank?
    (entry.purchase_price.to_f * entry.shares.to_f).round(2)
  end

  # Turn a { label => fraction } breakdown into a sorted array of rows.
  def weighted_list(hash)
    hash.map { |name, weight| { name: name, weight: weight.to_f.round(6) } }
        .sort_by { |row| -row[:weight] }
  end

  def holdings_as_of
    return @holdings_as_of if defined?(@holdings_as_of)
    @holdings_as_of = etf_entries.empty? ? nil :
      EtfHolding.where(etf_id: etf_entries.map(&:etf_id)).maximum(:as_of_date)
  end

  def prices_as_of
    times = etf_entries.map { |e| e.etf.price_usd_at }.compact
    times += asset_index.values.map(&:price_usd_at).compact
    times.max
  end

  def safe_max(klass, column)
    klass.maximum(column)
  rescue StandardError
    nil
  end
end
