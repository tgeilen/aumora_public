module YahooFinance
  # Daily closes per ticker, cached and fetched in parallel.
  #
  # Every window inside the last 5 years is sliced from one cached 5-year series
  # per ticker, so switching the chart period (1M/YTD/1Y/5Y) never re-hits
  # Yahoo. Series that include today expire after TTL so the latest close stays
  # current; failed/empty fetches are not cached. `force: true` re-fetches
  # (the "refresh from source" path) and overwrites the cache.
  class HistoryCache
    WINDOW      = 5.years
    TTL         = 1.hour
    PAST_TTL    = 1.week
    MAX_THREADS = 6

    def initialize(client: Client.new, force: false)
      @client = client
      @force  = force
    end

    # { ticker => { Date => close } } restricted to from..to.
    def closes(tickers, from:, to: Date.current)
      results = {}
      tickers.compact.uniq.each_slice(MAX_THREADS) do |slice|
        threads = slice.map do |ticker|
          Thread.new do
            Rails.application.executor.wrap { [ ticker, closes_for(ticker, from, to) ] }
          end
        end
        # The request thread may hold the autoload interlock; let the workers load.
        ActiveSupport::Dependencies.interlock.permit_concurrent_loads do
          threads.each { |t| ticker, series = t.value; results[ticker] = series }
        end
      end
      results
    end

    private

    attr_reader :client, :force

    def closes_for(ticker, from, to)
      window_start = (Date.current - WINDOW).to_date
      series =
        if from >= window_start
          cached(ticker, "5y", window_start, Date.current)
        else
          cached(ticker, "#{from}:#{to}", from, to)
        end
      series.select { |date, _| date >= from && date <= to }
    end

    def cached(ticker, range, from, to)
      ttl = to >= Date.current ? TTL : PAST_TTL
      Rails.cache.fetch("yahoo_hist:#{ticker}:#{range}", expires_in: ttl, force: force, skip_nil: true) do
        until_time = to >= Date.current ? Time.current : (to + 1).to_time
        bars = client.fetch_historical(ticker, from: from.to_time, to: until_time)
        bars.empty? ? nil : bars.to_h { |b| [ b[:date], b[:close] ] }
      end || {}
    end
  end
end
