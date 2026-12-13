# HoldingsPerformance — every holding's price performance next to the
# portfolio's over a window, as % change from the window start, aligned to the
# portfolio series' dates (Overview's "Holdings" view; the web's Holdings
# Performance chart). Prices come from the shared HistoryCache (one cached
# series per ticker, fetched in parallel); returns are in each listing's
# currency.
class HoldingsPerformance
  def initialize(portfolio, from:, to: Date.current, force: false)
    @portfolio = portfolio
    @from = from
    @to = to
    @force = force
  end

  def call
    perf = PortfolioPerformance.cached(@portfolio, from: @from, to: @to, force: @force)
    series = perf[:series] || []
    dates = series.map { |p| Date.parse(p[:date].to_s) }
    return { dates: [], portfolio: [], positions: [] } if dates.empty?

    base = series.first[:value].to_f
    portfolio = series.map { |p| base.positive? ? pct(p[:value].to_f / base) : nil }

    rows = positions
    closes = YahooFinance::HistoryCache.new(force: @force).closes(rows.filter_map { |r| r[:yahoo] }, from: @from, to: @to)

    {
      from: @from.to_s,
      to: @to.to_s,
      dates: dates.map(&:to_s),
      portfolio: portfolio,
      positions: rows.map { |r| r.except(:yahoo).merge(aligned(closes[r[:yahoo]] || {}, dates)) }
    }
  end

  private

  def positions
    total = @portfolio.total_allocation.to_f
    etfs = @portfolio.portfolio_entries.map do |e|
      { type: "etf", id: e.id, instrument_id: e.etf_id, name: e.etf.name, ticker: e.etf.ticker,
        yahoo: e.etf.yahoo_ticker.presence, weight: total.positive? ? (e.current_value.to_f / total).round(4) : nil }
    end
    assets = @portfolio.portfolio_asset_entries.map do |e|
      { type: "asset", id: e.id, instrument_id: e.asset_id, name: e.asset.name, ticker: e.asset.identifier.to_s.sub(/_.*/, ""),
        yahoo: e.asset.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(e.asset.identifier),
        weight: total.positive? ? (e.current_value.to_f / total).round(4) : nil }
    end
    (etfs + assets).sort_by { |r| -(r[:weight] || 0) }
  end

  # % change from the first close in the window, carried forward onto the
  # portfolio's dates (nil before the instrument has a price).
  def aligned(closes, dates)
    return { values: [], return_pct: nil } if closes.empty?

    sorted = closes.sort_by(&:first)
    base = sorted.first.last
    i = 0
    last = nil
    values = dates.map do |d|
      while i < sorted.size && sorted[i].first <= d
        last = sorted[i].last
        i += 1
      end
      last && base.to_f.positive? ? pct(last / base) : nil
    end
    { values: values, return_pct: values.compact.last }
  end

  def pct(ratio) = ((ratio - 1) * 100).round(2)
end
