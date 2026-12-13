# InstrumentPerformance — price history + return for a single stock or ETF.
#
# Resolves a ref to its Yahoo ticker and fetches the daily series (Yahoo, with the
# iShares NAV table as an ETF fallback). The series is the instrument's native
# listing currency; the chart shows normalized return, so currency is moot.
class InstrumentPerformance
  # Long windows (5y/10y/max) are thinned to about this many chart points; the
  # statistics are always computed on the full daily series first.
  MAX_CHART_POINTS = 600
  TRADING_DAYS = 252

  def initialize(ref, kind: "auto", from: 1.year.ago.to_date, to: Date.current, client: YahooFinance::Client.new)
    @ref = ref
    @kind = kind
    @from = from
    @to = to
    @client = client
  end

  def call
    result = InstrumentResolver.resolve(@ref, kind: @kind)
    unless result.status == :resolved
      return { ref: @ref, status: result.status, candidates: InstrumentResolver.candidates_json(result) }
    end

    record = result.record
    ticker = ticker_for(result.type, record)
    series = fetch_series(result.type, record, ticker)

    base = { ref: @ref, type: result.type, ticker: ticker, name: record.name,
             from: @from.to_s, to: @to.to_s }
    return base.merge(status: "no_data") if series.empty?

    first = series.first[:price].to_f
    last  = series.last[:price].to_f
    base.merge(
      status: "resolved",
      series: downsample(series),
      first_date: series.first[:date],
      last_date: series.last[:date],
      return_pct: first.zero? ? nil : ((last - first) / first).round(6),
      start_price: first.round(4),
      end_price: last.round(4)
    ).merge(statistics(series))
  end

  private

  # Annualized return (only over >= ~1 year, otherwise it extrapolates noise),
  # annualized volatility of daily log returns, and max peak-to-trough drawdown.
  def statistics(series)
    prices = series.map { |p| p[:price].to_f }.select(&:positive?)
    return {} if prices.size < 2

    years = (Date.parse(series.last[:date]) - Date.parse(series.first[:date])).to_f / 365.25
    cagr = years >= 0.95 ? ((prices.last / prices.first)**(1.0 / years) - 1).round(6) : nil

    log_returns = prices.each_cons(2).map { |a, b| Math.log(b / a) }
    mean = log_returns.sum / log_returns.size
    variance = log_returns.sum { |r| (r - mean)**2 } / [ log_returns.size - 1, 1 ].max
    peak = prices.first
    max_dd = prices.map { |p| peak = [ peak, p ].max; p / peak - 1 }.min

    { annualized_return: cagr,
      annualized_volatility: (Math.sqrt(variance) * Math.sqrt(TRADING_DAYS)).round(6),
      max_drawdown: max_dd.round(6) }
  end

  def downsample(series)
    return series if series.size <= MAX_CHART_POINTS

    step = (series.size.to_f / MAX_CHART_POINTS).ceil
    thinned = series.each_slice(step).map(&:first)
    thinned << series.last unless thinned.last.equal?(series.last)
    thinned
  end

  def ticker_for(type, record)
    if type == "etf"
      record.yahoo_ticker.presence || record.ticker
    else
      record.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(record.identifier)
    end
  end

  def fetch_series(type, record, ticker)
    series = ticker.present? ? yahoo_series(ticker) : []
    series.presence || (type == "etf" ? nav_series(record) : [])
  end

  def yahoo_series(ticker)
    @client.fetch_historical(ticker, from: @from.to_time, to: @to.to_time)
           .map { |b| { date: b[:date].to_s, price: b[:close].to_f } }
  end

  def nav_series(etf)
    EtfPriceHistory.where(etf_id: etf.id).between(@from, @to)
                   .map { |r| { date: r.date.to_s, price: r.nav.to_f } }
  end
end
