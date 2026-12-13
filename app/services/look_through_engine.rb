# LookThroughEngine — the deterministic look-through math, decoupled from records.
#
# It computes per-security exposure and the sector/country breakdown from a *set
# of positions* rather than from a persisted Portfolio. Positions are any objects
# that respond to the small interface used below:
#   ETF position   -> #current_value, #etf (an Etf), #etf_id
#   asset position -> #current_value, #shares, #asset (an Asset)
#
# Portfolio delegates its real associations here (behaviour unchanged); the
# scenario engine feeds the same methods a *hypothetical* position set, so a
# what-if portfolio is computed by exactly the same code as the real one — no
# duplicated math, no persistence (ROADMAP.md M5, VISION.md §6.1).
class LookThroughEngine
  def initialize(etf_positions:, asset_positions:)
    @etf_positions   = etf_positions.to_a
    @asset_positions = asset_positions.to_a
  end

  # Total exposure to individual securities (direct + via ETF look-through).
  def exposure
    result = { securities: [], total_portfolio_value: 0 }
    securities_map = {}

    total_etf_value   = etf_positions.sum(&:current_value)
    total_asset_value = asset_positions.sum(&:current_value)
    result[:total_portfolio_value] = total_etf_value.to_f + total_asset_value.to_f

    # Direct asset holdings first.
    asset_positions.each do |entry|
      asset  = entry.asset
      shares = entry.shares.to_f
      value  = entry.current_value.to_f
      key    = asset.identifier

      if securities_map[key].nil?
        securities_map[key] = {
          identifier: asset.identifier, name: asset.name, security_type: asset.asset_type,
          total_shares: shares, total_value: value,
          direct_shares: shares, direct_value: value, etf_shares: 0.0, etf_value: 0.0
        }
      else
        securities_map[key][:total_shares]  += shares
        securities_map[key][:total_value]   += value
        securities_map[key][:direct_shares] += shares
        securities_map[key][:direct_value]  += value
      end
    end

    # ETF holdings — preload to avoid N+1.
    if etf_positions.any?
      etf_ids = etf_positions.map(&:etf).map(&:id)

      etf_dates = {}
      EtfHolding.where(etf_id: etf_ids).group(:etf_id)
                .select("etf_id, MAX(as_of_date) as max_date")
                .each { |r| etf_dates[r.etf_id] = r.max_date }

      all_holdings = EtfHolding.includes(:asset)
                               .where(etf_id: etf_ids)
                               .where(as_of_date: etf_dates.values.uniq)
      holdings_by_etf = all_holdings.group_by(&:etf_id)
      entries_by_etf  = etf_positions.index_by(&:etf_id)

      etf_ids.each do |etf_id|
        entry = entries_by_etf[etf_id]
        next unless entry

        etf_value = entry.current_value.to_f
        next if etf_value.zero?

        latest_date = etf_dates[etf_id]
        next unless latest_date

        etf_holdings = holdings_by_etf[etf_id]&.select { |h| h.as_of_date == latest_date } || []
        next if etf_holdings.empty?

        etf_holdings.each do |holding|
          asset  = holding.asset
          weight = holding.weight.to_f
          security_value = (etf_value * weight).to_f

          price_usd      = asset&.price_usd.to_f
          security_shares = price_usd.positive? ? (security_value / price_usd).to_f : 0.0
          key = asset.identifier

          if securities_map[key].nil?
            securities_map[key] = {
              identifier: asset.identifier, name: asset.name, security_type: asset.asset_type,
              total_shares: security_shares, total_value: security_value,
              direct_shares: 0.0, direct_value: 0.0,
              etf_shares: security_shares, etf_value: security_value
            }
          else
            securities_map[key][:total_shares] += security_shares
            securities_map[key][:total_value]  += security_value
            securities_map[key][:etf_shares]   += security_shares
            securities_map[key][:etf_value]    += security_value
          end
        end
      end
    end

    result[:securities] = securities_map.values
    result
  end

  # Where each position's money ends up: positions (as a statement lists them)
  # -> the `top` biggest look-through securities, the rest pooled as OTHER.
  # Same identity and weights as #exposure. Values in USD.
  #   { total_value:, other_count:,
  #     sources: [{ id:, label:, name:, kind: "etf"|"stock", value: }],
  #     targets: [{ id:, label:, name:, value:, direct_value:, positions: }],  # last: OTHER
  #     links:   [{ source:, target:, value: }] }
  def flow(top: 5)
    sources = []
    contributions = Hash.new { |h, k| h[k] = Hash.new(0.0) } # source id -> security -> value
    names = {}

    holdings = latest_holdings_by_etf
    etf_positions.each do |entry|
      value = entry.current_value.to_f
      next unless value.positive?

      id = "etf:#{entry.etf_id}"
      sources << { id: id, label: entry.etf.ticker, name: entry.etf.name, kind: "etf", value: value }
      Array(holdings[entry.etf_id]).each do |h|
        next unless h.asset

        names[h.asset.identifier] ||= h.asset.name
        contributions[id][h.asset.identifier] += value * h.weight.to_f
      end
    end

    asset_positions.each do |entry|
      value = entry.current_value.to_f
      next unless value.positive?

      key = entry.asset.identifier
      id = "stock:#{key}"
      names[key] ||= entry.asset.name
      existing = sources.find { |s| s[:id] == id }
      existing ? existing[:value] += value : sources << { id: id, label: key, name: entry.asset.name, kind: "stock", value: value }
      contributions[id][key] += value
    end

    totals = Hash.new(0.0)
    contributions.each_value { |by| by.each { |key, v| totals[key] += v } }
    top_keys = totals.sort_by { |_, v| -v }.first(top).map(&:first)

    links = []
    other = Hash.new(0.0)
    contributions.each do |source_id, by|
      by.each do |key, v|
        top_keys.include?(key) ? links << { source: source_id, target: key, value: v } : other[source_id] += v
      end
    end
    other.each { |source_id, v| links << { source: source_id, target: "OTHER", value: v } if v.positive? }

    targets = top_keys.map do |key|
      direct = contributions["stock:#{key}"][key] if contributions.key?("stock:#{key}")
      { id: key, label: key, name: names[key], value: totals[key], direct_value: direct.to_f,
        positions: links.count { |l| l[:target] == key } }
    end
    other_total = other.values.sum
    targets << { id: "OTHER", label: "Other", name: nil, value: other_total, direct_value: 0.0, positions: other.size } if other_total.positive?

    sources.sort_by! { |s| [ s[:kind] == "etf" ? 0 : 1, -s[:value] ] }
    { total_value: sources.sum { |s| s[:value] }, other_count: [ totals.size - top_keys.size, 0 ].max,
      sources: sources, targets: targets, links: links }
  end

  # Combined sector/country/stock breakdown, weighted to the whole portfolio.
  def breakdown
    result = { stocks: {}, industries: {}, countries: {} }
    process_etf_holdings(result)
    process_direct_asset_holdings(result)
    result
  end

  # The biggest look-through holdings inside each sector and country:
  # { industries: { label => [{ identifier, name, weight }] }, countries: {...} }
  # (weights of the whole portfolio, largest first, `limit` per category).
  def category_members(limit: 25)
    result = { stocks: {}, industries: {}, countries: {}, members: { industries: {}, countries: {} } }
    process_etf_holdings(result)
    process_direct_asset_holdings(result)
    result[:members].transform_values do |by_label|
      by_label.transform_values do |assets|
        assets.values.sort_by { |a| -a[:weight] }.first(limit).map { |a| a.merge(weight: a[:weight].round(6)) }
      end
    end
  end

  private

  attr_reader :etf_positions, :asset_positions

  # etf_id -> its holdings on the latest as-of date.
  def latest_holdings_by_etf
    etf_ids = etf_positions.map(&:etf_id)
    return {} if etf_ids.empty?

    dates = EtfHolding.where(etf_id: etf_ids).group(:etf_id).maximum(:as_of_date)
    EtfHolding.includes(:asset).where(etf_id: etf_ids, as_of_date: dates.values.uniq)
              .group_by(&:etf_id)
              .to_h { |etf_id, hs| [ etf_id, hs.select { |h| h.as_of_date == dates[etf_id] } ] }
  end

  def total_allocation
    etf_positions.sum(&:current_value).to_f + asset_positions.sum(&:current_value).to_f
  end

  def process_etf_holdings(result)
    return if etf_positions.empty?

    total_value = total_allocation
    return if total_value <= 0

    etf_ids = etf_positions.map(&:etf).map(&:id)

    etf_dates = {}
    EtfHolding.where(etf_id: etf_ids).group(:etf_id)
              .select("etf_id, MAX(as_of_date) as max_date")
              .each { |r| etf_dates[r.etf_id] = r.max_date }

    all_holdings = EtfHolding.includes(:asset)
                             .where(etf_id: etf_ids)
                             .where(as_of_date: etf_dates.values.uniq)
    holdings_by_etf = all_holdings.group_by(&:etf_id)

    etf_positions.each do |entry|
      weight_multiplier = entry.current_value / total_value
      latest_date = etf_dates[entry.etf_id]
      next unless latest_date

      etf_holdings = holdings_by_etf[entry.etf_id]&.select { |h| h.as_of_date == latest_date } || []
      next if etf_holdings.empty?

      etf_holdings.each do |holding|
        weighted_percent = holding.weight * weight_multiplier
        accumulate(result, holding.asset, holding.industry, holding.country, weighted_percent)
      end
    end
  end

  def process_direct_asset_holdings(result)
    total_value = total_allocation
    return if total_value.zero?

    asset_positions.each do |entry|
      asset = entry.asset
      weight_percent = entry.current_value / total_value
      accumulate(result, asset, asset.industry, asset.country, weight_percent)
    end
  end

  def accumulate(result, asset, industry, country, weighted_percent)
    asset_key = "#{asset.identifier}:#{asset.name}"
    result[:stocks][asset_key] ||= 0
    result[:stocks][asset_key] += weighted_percent

    if industry.present?
      result[:industries][industry] ||= 0
      result[:industries][industry] += weighted_percent
    end

    member(result, :industries, industry, asset, weighted_percent) if industry.present?
    return if country.blank?

    result[:countries][country] ||= 0
    result[:countries][country] += weighted_percent
    member(result, :countries, country, asset, weighted_percent)
  end

  # Per-category asset weights, only when category_members asked for them.
  def member(result, dimension, label, asset, weighted_percent)
    return unless result[:members]

    row = (result[:members][dimension][label] ||= {})[asset.identifier] ||=
      { id: asset.id, identifier: asset.identifier, name: asset.name, weight: 0.0 }
    row[:weight] += weighted_percent.to_f
  end
end
