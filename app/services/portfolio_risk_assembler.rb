# Assembles the risk-metrics request payload for the analytical service.
#
# Method (decided in design): measure the portfolio "as it stands now" — current
# weights held constant, replayed through history. Purchase dates are ignored, so
# this is independent of the (unreliable) cost-basis dates. Rails owns the data
# clients (Yahoo + iShares NAV); the analytical service does the statistics.
#
# Price series are cached (12h) per ticker so a risk-card load doesn't re-hit
# Yahoo for every position on every request — the same series barely moves
# intraday, and this keeps us clear of rate limits.
class PortfolioRiskAssembler
  BENCHMARK_TICKER = "ACWI"        # iShares MSCI ACWI ETF
  BENCHMARK_NAME   = "MSCI ACWI"
  RISK_FREE_RATE   = 0.04          # configurable annual rate for Sharpe/Sortino
  WINDOWS          = [ 1, 3 ].freeze # lookback years
  LOOKBACK         = 3.years
  CACHE_TTL        = 12.hours

  def initialize(portfolio, client: YahooFinance::Client.new, force: false)
    @portfolio = portfolio
    @client = client
    @from = LOOKBACK.ago
    @force = force
  end

  def call
    {
      positions: positions_payload,
      benchmark_series: benchmark_series,
      benchmark_name: BENCHMARK_NAME,
      risk_free_rate: RISK_FREE_RATE,
      windows: WINDOWS
    }
  end

  # Stable signature of *what* the portfolio holds (ETF + asset membership).
  # Drives the risk-result cache key: add or remove a position and the key
  # changes, so the next load recomputes; price drift alone does not. Weights
  # are deliberately excluded (they move with every price tick) — a rebalance
  # is refreshed via the manual recompute button or the 12h TTL.
  def fingerprint
    ids = portfolio.portfolio_entries.pluck(:etf_id).map { |id| "e#{id}" } +
          portfolio.portfolio_asset_entries.pluck(:asset_id).map { |id| "a#{id}" }
    Digest::MD5.hexdigest(ids.sort.join(","))
  end

  # Drops the cached price series of the held positions + benchmark, so the
  # next computation re-fetches them (the manual "refresh from source").
  def self.bust_series!(portfolio)
    portfolio.portfolio_entries.each { |e| Rails.cache.delete("risk_series:etf:#{e.etf_id}:3y") }
    portfolio.portfolio_asset_entries.each { |e| Rails.cache.delete("risk_series:asset:#{e.asset_id}:3y") }
    Rails.cache.delete("risk_series:benchmark:#{BENCHMARK_TICKER}:3y")
  end

  private

  attr_reader :portfolio, :client, :from, :force

  def positions_payload
    etf_entries = portfolio.portfolio_entries.includes(:etf).to_a
    asset_entries = portfolio.portfolio_asset_entries.includes(:asset).to_a

    total_value = (etf_entries + asset_entries).sum { |e| e.current_value.to_f }
    return [] if total_value <= 0

    rows = etf_entries.map do |entry|
      {
        identifier: entry.etf.yahoo_ticker.presence || entry.etf.ticker,
        name: entry.etf.name,
        weight: entry.current_value.to_f / total_value,
        series: etf_series(entry.etf)
      }
    end

    rows += asset_entries.map do |entry|
      {
        identifier: entry.asset.identifier,
        name: entry.asset.name,
        weight: entry.current_value.to_f / total_value,
        series: asset_series(entry.asset)
      }
    end

    rows
  end

  # ETF price history: Yahoo first, iShares NAV (etf_price_histories) as fallback.
  def etf_series(etf)
    Rails.cache.fetch("risk_series:etf:#{etf.id}:3y", expires_in: CACHE_TTL, force: force) do
      if etf.yahoo_ticker.present?
        series = bars_to_hash(client.fetch_historical(etf.yahoo_ticker, from: from))
        series.presence || ishares_nav_series(etf)
      else
        ishares_nav_series(etf)
      end
    end
  end

  def asset_series(asset)
    ticker = asset.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(asset.identifier)
    return {} if ticker.blank?

    Rails.cache.fetch("risk_series:asset:#{asset.id}:3y", expires_in: CACHE_TTL, force: force) do
      bars_to_hash(client.fetch_historical(ticker, from: from))
    end
  end

  def benchmark_series
    Rails.cache.fetch("risk_series:benchmark:#{BENCHMARK_TICKER}:3y", expires_in: CACHE_TTL, force: force) do
      bars_to_hash(client.fetch_historical(BENCHMARK_TICKER, from: from))
    end
  end

  def ishares_nav_series(etf)
    EtfPriceHistory.where(etf_id: etf.id).between(from.to_date, Date.current)
                   .each_with_object({}) { |r, h| h[r.date.to_s] = r.nav.to_f }
  end

  def bars_to_hash(bars)
    bars.each_with_object({}) { |b, h| h[b[:date].to_s] = b[:close] }
  end
end
