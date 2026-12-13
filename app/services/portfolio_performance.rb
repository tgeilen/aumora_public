# PortfolioPerformance — per-position P&L plus the portfolio's value series
# over a window (Overview/Holdings). Series: Yahoo daily closes (cached and
# fetched in parallel via YahooFinance::HistoryCache), iShares NAV as fallback.
#
# Shared by the API and PortfolioCacheWarmJob, so both fill the same cache.
class PortfolioPerformance
  def initialize(portfolio, from:, to: Date.current, force: false)
    @portfolio = portfolio
    @from = from
    @to = to
    @force = force
  end

  # Cached per composition + prices + window; force re-fetches the histories.
  def self.cached(portfolio, from:, to: Date.current, force: false)
    PortfolioCache.new(portfolio).fetch(:performance, depends_on: %i[composition prices],
                                                      params: [ from, to ], force: force) do
      new(portfolio, from: from, to: to, force: force).call
    end
  end

  def call
    all_positions = etf_positions + asset_positions
    {
      summary: summary(all_positions),
      positions: all_positions,
      series: series,
      from: from.to_s,
      to: to.to_s
    }
  end

  private

  attr_reader :portfolio, :from, :to, :force

  # day_change_pct is stored by PriceRefreshJob (every 15 min).
  def etf_positions
    portfolio.portfolio_entries.map do |entry|
      position(entry, type: "etf", name: entry.etf.name,
                      ticker: entry.etf.yahoo_ticker.presence || entry.etf.ticker,
                      day_change_pct: entry.etf.day_change_pct)
    end
  end

  def asset_positions
    portfolio.portfolio_asset_entries.map do |entry|
      position(entry, type: "asset", name: entry.asset.name, ticker: entry.asset.identifier,
                      day_change_pct: entry.asset.day_change_pct)
    end
  end

  def position(entry, type:, name:, ticker:, day_change_pct:)
    cost = entry.purchase_price.present? ? (entry.purchase_price.to_f * entry.shares.to_f).round(2) : nil
    val  = entry.current_value.to_f.round(2)
    gain = cost ? (val - cost).round(2) : nil
    pct  = cost&.positive? ? ((gain / cost) * 100).round(2) : nil

    { type: type, id: entry.id, name: name, ticker: ticker,
      shares: entry.shares.to_f, purchase_price: entry.purchase_price&.to_f,
      purchase_date: entry.purchase_date&.to_s, cost_basis: cost,
      current_price: entry.current_price.to_f, current_value: val,
      absolute_gain: gain, return_pct: pct, day_change_pct: day_change_pct&.to_f }
  end

  def summary(all_positions)
    has_cost   = all_positions.any? { |p| p[:cost_basis].present? }
    total_cost = all_positions.filter_map { |p| p[:cost_basis] }.sum
    total_val  = all_positions.sum { |p| p[:current_value] }
    total_gain = has_cost ? (total_val - total_cost).round(2) : nil
    total_pct  = has_cost && total_cost.positive? ? ((total_gain / total_cost) * 100).round(2) : nil

    { cost_basis: has_cost ? total_cost.round(2) : nil, current_value: total_val.round(2),
      absolute_gain: total_gain, return_pct: total_pct }
  end

  def series
    yahoo_pos   = [] # { ticker (yahoo), shares, from, etf_id (for NAV fallback) }
    ishares_pos = [] # { etf_id, ticker (etf), shares, from }

    portfolio.portfolio_entries.each do |entry|
      if entry.etf.yahoo_ticker.present?
        yahoo_pos << { ticker: entry.etf.yahoo_ticker, shares: entry.shares.to_f,
                       from: entry.purchase_date || from, etf_id: entry.etf.id }
      else
        ishares_pos << { etf_id: entry.etf.id, shares: entry.shares.to_f,
                         ticker: entry.etf.ticker, from: entry.purchase_date || from }
      end
    end

    portfolio.portfolio_asset_entries.each do |entry|
      ticker = entry.asset.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(entry.asset.identifier)
      next if ticker.blank?

      yahoo_pos << { ticker: ticker, shares: entry.shares.to_f, from: entry.purchase_date || from }
    end

    price_series = {}
    if yahoo_pos.any?
      closes = YahooFinance::HistoryCache.new(force: force).closes(yahoo_pos.map { |p| p[:ticker] }, from: from, to: to)
      closes.each { |ticker, prices| price_series[ticker] = prices if prices.any? }

      # Yahoo positions without bars fall back to the iShares NAV if available.
      yahoo_pos.each do |pos|
        next if price_series[pos[:ticker]]&.any? || !pos[:etf_id]

        nav = nav_series(pos[:etf_id])
        price_series[pos[:ticker]] = nav if nav.any?
      end
    end

    ishares_pos.uniq { |p| p[:etf_id] }.each do |pos|
      nav = nav_series(pos[:etf_id])
      price_series[pos[:ticker]] = nav if nav.any?
    end

    return [] if price_series.empty?

    series_positions = yahoo_pos.map { |p| p.slice(:ticker, :shares, :from) } +
                       ishares_pos.map { |p| p.slice(:ticker, :shares, :from) }
    all_dates = price_series.values.flat_map(&:keys).uniq.sort

    # Seed with each ticker's earliest close so the first point isn't
    # artificially low when tickers start trading on different days.
    last_prices = price_series.transform_values { |prices| prices.min_by { |d, _| d }&.last }.compact

    all_dates.map do |date|
      price_series.each { |ticker, prices| last_prices[ticker] = prices[date] if prices[date] }

      value = series_positions.sum do |pos|
        next 0.0 if pos[:from] && date < pos[:from]

        (last_prices[pos[:ticker]] || 0.0) * pos[:shares]
      end
      { date: date.to_s, value: value.round(2) }
    end
  end

  def nav_series(etf_id)
    EtfPriceHistory.where(etf_id: etf_id).between(from, to).each_with_object({}) { |r, h| h[r.date] = r.nav.to_f }
  end
end
