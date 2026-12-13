require "test_helper"

class PortfolioCacheTest < ActiveSupport::TestCase
  # Test env uses :null_store; these tests need a real cache.
  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new

    @provider = EtfProvider.create!(name: "iShares Test")
    @etf = Etf.create!(ticker: "TEST", name: "Test ETF", provider: @provider,
                       yahoo_ticker: "TEST.DE", price_usd: 100, price_usd_at: Time.current)
    @asset = Asset.create!(identifier: "GOOGL", name: "Alphabet", asset_type: "Equity",
                           yahoo_ticker: "GOOGL", price_usd: 150, price_usd_at: Time.current)
    user = User.create!(email: "cache@test.com", password: "password123",
                        password_confirmation: "password123", confirmed_at: Time.current)
    @portfolio = user.portfolios.create!(name: "Cache PF")
    @portfolio.portfolio_entries.create!(etf: @etf, shares: 10)
    @portfolio.portfolio_asset_entries.create!(asset: @asset, shares: 4)
  end

  teardown { Rails.cache = @original_cache }

  def reloaded
    Portfolio.includes(portfolio_entries: :etf, portfolio_asset_entries: :asset).find(@portfolio.id)
  end

  def fetch(depends_on: PortfolioCache::DEPENDENCIES)
    calls = 0
    value = PortfolioCache.new(reloaded).fetch(:view, depends_on: depends_on) { calls += 1; :computed }
    [ value, calls ]
  end

  test "serves the cached value while nothing it depends on changed" do
    assert_equal [ :computed, 1 ], fetch
    assert_equal [ :computed, 0 ], fetch
  end

  test "a price change re-keys price-dependent views only" do
    fetch
    fetch(depends_on: %i[composition holdings])
    @asset.update!(price_usd: 151, price_usd_at: 1.minute.from_now)

    assert_equal 1, fetch.last
    assert_equal 0, fetch(depends_on: %i[composition holdings]).last
  end

  test "an ETF holdings sync and an edited position re-key the view" do
    fetch
    @etf.update!(last_updated_at: Time.current)
    assert_equal 1, fetch.last

    @portfolio.portfolio_asset_entries.first.update!(shares: 5)
    assert_equal 1, fetch.last
  end

  test "bust! recomputes everything on the next read" do
    fetch
    PortfolioCache.bust!(@portfolio.id)
    assert_equal 1, fetch.last
    assert_equal 0, fetch.last
  end

  test "force recomputes and re-caches" do
    fetch
    calls = 0
    PortfolioCache.new(reloaded).fetch(:view, force: true) { calls += 1; :fresh }
    assert_equal 1, calls
    assert_equal [ :fresh, 0 ], fetch
  end
end

class YahooHistoryCacheTest < ActiveSupport::TestCase
  class FakeYahoo
    attr_reader :calls

    def initialize(bars_by_symbol)
      @bars = bars_by_symbol
      @calls = Hash.new(0)
      @lock = Mutex.new
    end

    def fetch_historical(symbol, from:, to:)
      @lock.synchronize { @calls[symbol] += 1 }
      @bars.fetch(symbol, [])
    end
  end

  setup do
    @original_cache = Rails.cache
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    @days = [ Date.current - 400, Date.current - 20, Date.current - 1 ]
    @yahoo = FakeYahoo.new(
      "AAA" => @days.each_with_index.map { |d, i| { date: d, close: 10.0 + i } },
      "BBB" => @days.map { |d| { date: d, close: 5.0 } }
    )
  end

  teardown { Rails.cache = @original_cache }

  test "slices every window from one cached series per ticker" do
    cache = YahooFinance::HistoryCache.new(client: @yahoo)

    year = cache.closes(%w[AAA BBB], from: Date.current << 12)
    month = cache.closes(%w[AAA BBB], from: Date.current << 1)

    assert_equal({ @days[1] => 11.0, @days[2] => 12.0 }, year["AAA"])
    assert_equal({ @days[1] => 11.0, @days[2] => 12.0 }, month["AAA"])
    assert_equal 3, cache.closes(%w[AAA], from: Date.current << 24)["AAA"].size
    assert_equal({ "AAA" => 1, "BBB" => 1 }, @yahoo.calls)
  end

  test "does not cache empty fetches, and force re-fetches" do
    YahooFinance::HistoryCache.new(client: @yahoo).closes(%w[NONE AAA], from: Date.current << 1)
    YahooFinance::HistoryCache.new(client: @yahoo).closes(%w[NONE AAA], from: Date.current << 1)
    assert_equal 2, @yahoo.calls["NONE"]
    assert_equal 1, @yahoo.calls["AAA"]

    YahooFinance::HistoryCache.new(client: @yahoo, force: true).closes(%w[AAA], from: Date.current << 1)
    assert_equal 2, @yahoo.calls["AAA"]
  end
end
