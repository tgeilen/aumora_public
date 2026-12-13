# ReturnContribution — what drove the portfolio's return over a window, per
# holding, split into price, dividends and currency, in the display currency.
# Plus the benchmark (MSCI ACWI) over the same window for comparison.
#
# Per position (current shares, held since the window start or its purchase
# date — Aumora has positions, not a transaction ledger):
#   price    = shares · (P1 − P0) / FX0           local price move at the start rate
#   currency = shares · P1 · (1/FX1 − 1/FX0)      the rate change on today's value
#   dividend = Σ shares · d_t / FX_t              cash distributions in the window
# where FX = units of the listing currency per 1 unit of display currency.
# Contributions are in percentage points of the capital at work (value at the
# window start, plus positions opened during it at their entry value), so they
# add up to the portfolio's return.
class ReturnContribution
  CACHE_TTL = 6.hours
  BENCHMARK_TICKER = PortfolioRiskAssembler::BENCHMARK_TICKER
  BENCHMARK_NAME   = PortfolioRiskAssembler::BENCHMARK_NAME
  # Sub-unit listings (pence, cents) quoted in hundredths of the currency.
  SUBUNITS = { "GBp" => "GBP", "GBX" => "GBP", "ZAc" => "ZAR", "ILA" => "ILS" }.freeze

  def initialize(portfolio, from:, to: Date.current, currency: "EUR", client: YahooFinance::Client.new)
    @portfolio = portfolio
    @from = from
    @to = to
    @currency = currency.to_s.upcase
    @client = client
  end

  def call
    list = positions
    prefetch(list.map(&:ticker) + [ BENCHMARK_TICKER ])
    currencies = (list.map(&:ticker) + [ BENCHMARK_TICKER ]).filter_map { |t| history(t)&.dig(:currency) }
    prefetch(currencies.map { |c| listing_currency(c).first }.uniq.reject { |c| c == @currency }.map { |c| "#{@currency}#{c}=X" })

    rows = list.map { |p| contribution(p) }
    covered = rows.select { |r| r[:status] == "ok" }
    capital = covered.sum { |r| r[:start_value] }
    total = covered.sum { |r| r[:total] }

    covered.each do |r|
      %i[price dividends currency total].each do |k|
        r[:"#{k}_pp"] = capital.positive? ? (r[k] / capital * 100).round(2) : nil
      end
      r[:return_pct] = r[:start_value].positive? ? (r[:total] / r[:start_value] * 100).round(2) : nil
    end

    {
      currency: @currency,
      from: @from.to_s,
      to: @to.to_s,
      capital: capital.round(2),
      gain: total.round(2),
      return_pct: capital.positive? ? (total / capital * 100).round(2) : nil,
      effects: %i[price dividends currency].to_h do |k|
        sum = covered.sum { |r| r[k] }
        [ k, { amount: sum.round(2), pp: capital.positive? ? (sum / capital * 100).round(2) : nil } ]
      end,
      benchmark: benchmark,
      positions: covered.sort_by { |r| -r[:total].abs }.map { |r| r.except(:status) },
      uncovered: rows.reject { |r| r[:status] == "ok" }.map { |r| r.slice(:name, :ticker) },
      method: "current share counts held since the window start (or purchase date); " \
              "prices in each listing's currency, converted at daily rates. Currency effects " \
              "appear only for holdings quoted in a foreign currency: a EUR-listed ETF of US " \
              "stocks carries its dollar effect inside its price"
    }
  end

  private

  Position = Struct.new(:kind, :id, :name, :ticker, :shares, :since, keyword_init: true)

  def positions
    etfs = @portfolio.portfolio_entries.map do |e|
      Position.new(kind: "etf", id: e.id, name: e.etf.name, ticker: e.etf.yahoo_ticker.presence,
                   shares: e.shares.to_f, since: e.purchase_date)
    end
    assets = @portfolio.portfolio_asset_entries.map do |e|
      Position.new(kind: "asset", id: e.id, name: e.asset.name,
                   ticker: e.asset.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(e.asset.identifier),
                   shares: e.shares.to_f, since: e.purchase_date)
    end
    etfs + assets
  end

  def contribution(pos)
    base = { kind: pos.kind, id: pos.id, name: pos.name, ticker: pos.ticker }
    start = [ @from, pos.since ].compact.max
    return base.merge(status: "not_held") if start > @to

    hist = history(pos.ticker)
    return base.merge(status: "no_data") unless hist && hist[:closes].any?

    closes = hist[:closes]
    d0 = closes.keys.select { |d| d >= start }.min
    d1 = closes.keys.select { |d| d <= @to }.max
    return base.merge(status: "no_data") unless d0 && d1 && d1 > d0

    ccy, scale = listing_currency(hist[:currency])
    p0 = closes[d0] * scale
    p1 = closes[d1] * scale
    fx0 = fx(ccy, d0)
    fx1 = fx(ccy, d1)
    return base.merge(status: "no_fx") unless fx0 && fx1

    dividends = hist[:dividends].select { |d, _| d > d0 && d <= d1 }
                                .sum { |d, amount| pos.shares * amount * scale / (fx(ccy, d) || fx1) }
    price = pos.shares * (p1 - p0) / fx0
    currency = pos.shares * p1 * (1 / fx1 - 1 / fx0)

    base.merge(status: "ok", listing_currency: ccy, from: d0.to_s, to: d1.to_s,
               start_value: (pos.shares * p0 / fx0).round(2), end_value: (pos.shares * p1 / fx1).round(2),
               price: price.round(2), dividends: dividends.round(2), currency: currency.round(2),
               total: (price + dividends + currency).round(2))
  end

  def benchmark
    hist = history(BENCHMARK_TICKER)
    return nil unless hist && hist[:closes].any?

    closes = hist[:closes]
    d0 = closes.keys.select { |d| d >= @from }.min
    d1 = closes.keys.select { |d| d <= @to }.max
    return nil unless d0 && d1 && d1 > d0

    ccy, scale = listing_currency(hist[:currency])
    fx0 = fx(ccy, d0)
    fx1 = fx(ccy, d1)
    return nil unless fx0 && fx1

    divs = hist[:dividends].select { |d, _| d > d0 && d <= d1 }.sum { |d, a| a * scale / (fx(ccy, d) || fx1) }
    v0 = closes[d0] * scale / fx0
    v1 = closes[d1] * scale / fx1
    { name: BENCHMARK_NAME, ticker: BENCHMARK_TICKER, return_pct: ((v1 + divs - v0) / v0 * 100).round(2) }
  end

  def listing_currency(raw)
    return [ @currency, 1.0 ] if raw.blank?
    return [ SUBUNITS[raw], 0.01 ] if SUBUNITS.key?(raw)

    [ raw.upcase, 1.0 ]
  end

  # Units of `ccy` per 1 display-currency unit on `date` (last known rate).
  def fx(ccy, date)
    return 1.0 if ccy == @currency

    series = fx_series(ccy)
    return nil if series.empty?

    series[date] || series.select { |d, _| d <= date }.max_by(&:first)&.last || series.min_by(&:first).last
  end

  def fx_series(ccy)
    @fx ||= {}
    @fx[ccy] ||= (history("#{@currency}#{ccy}=X")&.dig(:closes) || {})
  end

  # Fill the cache for many tickers at once (Yahoo round-trips dominate).
  def prefetch(tickers)
    tickers.compact.uniq.each_slice(6) do |slice|
      threads = slice.map do |t|
        Thread.new { Rails.application.executor.wrap { history(t) } }
      end
      ActiveSupport::Dependencies.interlock.permit_concurrent_loads { threads.each(&:join) }
    end
  end

  def history(ticker)
    return nil if ticker.blank?

    from = @from - 7
    Rails.cache.fetch("yahoo_hist_ev:#{ticker}:#{from}:#{@to}", expires_in: CACHE_TTL, skip_nil: true) do
      @client.fetch_history_with_events(ticker, from: from.to_time, to: (@to + 1).to_time)
    end
  end
end
