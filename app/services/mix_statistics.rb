# MixStatistics — historic annualized return and volatility of an allocation
# (a list of instruments with weights), for projections of portfolios that do
# not exist yet ("€400k into 80% MSCI World / 20% tech").
#
# Daily closes per instrument (Yahoo, via HistoryCache) over the common window
# of up to YEARS, combined into a daily-rebalanced portfolio return:
#   r_t = Σ w_i · (p_i,t / p_i,t-1 − 1)
# Instruments without enough history are left out and reported via `coverage`
# (the weight that was priced). Prices are in each listing's own currency.
class MixStatistics
  YEARS = 10
  MIN_DAYS = 250
  TRADING_DAYS = 252
  # A young listing (e.g. a 2024 IPO) would cut the common window to its age;
  # leave the youngest out while the rest still covers this share of the weight.
  MIN_COVERAGE = 0.9

  Holding = Struct.new(:name, :ticker, :weight, keyword_init: true)

  def initialize(holdings, history: YahooFinance::HistoryCache.new)
    @holdings = holdings.select { |h| h.weight.to_f.positive? }
    @history = history
  end

  # Holdings from real/virtual positions (anything with etf/asset + current_value).
  def self.from_positions(etf_positions, asset_positions)
    rows = etf_positions.map { |p| [ p.etf.name, p.etf.yahoo_ticker.presence, p.current_value.to_f ] } +
           asset_positions.map do |p|
             [ p.asset.name, p.asset.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(p.asset.identifier), p.current_value.to_f ]
           end
    total = rows.sum { |r| r[2] }
    return new([]) if total <= 0

    new(rows.map { |name, ticker, value| Holding.new(name: name, ticker: ticker, weight: value / total) })
  end

  def call
    total_weight = @holdings.sum { |h| h.weight.to_f }
    return nil if total_weight <= 0

    closes = @history.closes(@holdings.filter_map(&:ticker), from: Date.current - YEARS.years)
    usable = @holdings.select { |h| h.ticker && closes[h.ticker].to_h.size >= MIN_DAYS }
    return nil if usable.empty?

    usable = widen_window(usable, closes, total_weight)

    start = usable.map { |h| closes[h.ticker].keys.min }.max
    dates = usable.flat_map { |h| closes[h.ticker].keys }.select { |d| d >= start }.uniq.sort
    return nil if dates.size < MIN_DAYS

    used_weight = usable.sum { |h| h.weight.to_f }
    weights = usable.group_by(&:ticker).transform_values { |hs| hs.sum { |h| h.weight.to_f } / used_weight }
    returns = daily_returns(dates, weights.keys, closes, weights)

    growth = returns.reduce(1.0) { |acc, r| acc * (1 + r) }
    years = (dates.last - dates.first).to_f / 365.25
    mean = returns.sum / returns.size
    variance = returns.sum { |r| (r - mean)**2 } / (returns.size - 1)

    {
      annualized_return: (growth**(1 / years) - 1).round(4),
      volatility: (Math.sqrt(variance) * Math.sqrt(TRADING_DAYS)).round(4),
      from: dates.first.to_s,
      to: dates.last.to_s,
      years: years.round(1),
      coverage: (used_weight / total_weight).round(4),
      excluded: (@holdings - usable).map(&:name)
    }
  end

  private

  def widen_window(usable, closes, total_weight)
    rows = usable.sort_by { |h| closes[h.ticker].keys.min }
    while rows.size > 1
      youngest = rows.last
      rest = rows[0...-1]
      break if rest.sum { |h| h.weight.to_f } / total_weight < MIN_COVERAGE
      break if closes[youngest.ticker].keys.min <= closes[rest.last.ticker].keys.min

      rows = rest
    end
    rows
  end

  # Forward-fills each instrument across the other listings' trading days.
  def daily_returns(dates, tickers, closes, weights)
    last = tickers.to_h { |t| [ t, closes[t][dates.first] || closes[t].select { |d, _| d <= dates.first }.max_by(&:first)&.last ] }
    dates.drop(1).map do |date|
      tickers.sum do |t|
        price = closes[t][date] || last[t]
        r = last[t].to_f.positive? ? price / last[t] - 1 : 0.0
        last[t] = price
        weights[t] * r
      end
    end
  end
end
