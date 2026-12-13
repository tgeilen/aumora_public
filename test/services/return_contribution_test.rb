require "test_helper"

class ReturnContributionTest < ActiveSupport::TestCase
  D0 = Date.new(2026, 1, 2)
  D1 = Date.new(2026, 6, 1)
  MID = Date.new(2026, 3, 2)

  class FakeClient
    def initialize(data) = @data = data
    def fetch_history_with_events(symbol, from:, to:) = @data[symbol]
  end

  setup do
    asset = Asset.create!(identifier: "AAA", name: "Triple A", asset_type: "equity", yahoo_ticker: "AAA", price_usd: 110)
    user = User.create!(email: "contrib@test.com", password: "password123", password_confirmation: "password123",
                        confirmed_at: Time.current)
    @portfolio = user.portfolios.create!(name: "Contrib PF")
    @portfolio.portfolio_asset_entries.create!(asset: asset, shares: 10)
    @client = FakeClient.new(
      "AAA" => { currency: "USD", closes: { D0 => 100.0, MID => 105.0, D1 => 110.0 }, dividends: { MID => 1.0 } },
      "EURUSD=X" => { currency: "USD", closes: { D0 => 1.0, MID => 1.05, D1 => 1.1 }, dividends: {} },
      "ACWI" => { currency: "USD", closes: { D0 => 50.0, D1 => 55.0 }, dividends: {} }
    )
  end

  test "splits each holding's gain into price, dividends and currency" do
    r = ReturnContribution.new(@portfolio, from: D0, to: D1, currency: "EUR", client: @client).call
    pos = r[:positions].sole

    assert_in_delta 100.0, pos[:price], 0.01          # 10 × (110 − 100) / 1.0
    assert_in_delta(-100.0, pos[:currency], 0.01)     # 10 × 110 × (1/1.1 − 1)
    assert_in_delta 9.52, pos[:dividends], 0.01       # 10 × 1 / 1.05
    assert_in_delta 1000.0, r[:capital], 0.01
    assert_in_delta 0.95, r[:return_pct], 0.01
    assert_in_delta 10.0, r[:effects][:price][:pp], 0.01
    assert_in_delta 0.0, r[:benchmark][:return_pct], 0.01 # +10% in USD, −9.1% from EUR/USD
  end

  test "positions without price history are listed as uncovered" do
    @portfolio.portfolio_asset_entries.create!(asset: Asset.create!(identifier: "ZZZ", name: "No data", asset_type: "equity"), shares: 1)
    r = ReturnContribution.new(@portfolio, from: D0, to: D1, client: @client).call
    assert_equal [ "No data" ], r[:uncovered].map { |u| u[:name] }
  end
end

class InstrumentCorrelationTest < ActiveSupport::TestCase
  class FakeHistory
    def initialize(series) = @series = series
    def closes(tickers, from:, to: Date.current) = tickers.to_h { |t| [ t, @series.fetch(t, {}) ] }
  end

  setup do
    provider = EtfProvider.create!(name: "iShares Corr")
    @a = Etf.create!(ticker: "WRLD", name: "World A", provider: provider, yahoo_ticker: "WRLD")
    @b = Etf.create!(ticker: "WRLB", name: "World B", provider: provider, yahoo_ticker: "WRLB")
    @c = Etf.create!(ticker: "GOLD", name: "Gold", provider: provider, yahoo_ticker: "GOLD")
    apple = Asset.create!(identifier: "AAPLX", name: "Apple", asset_type: "equity")
    [ @a, @b ].each { |e| e.holdings.create!(asset: apple, weight: 0.6, as_of_date: Date.current) }
    user = User.create!(email: "corr@test.com", password: "password123", password_confirmation: "password123",
                        confirmed_at: Time.current)
    @portfolio = user.portfolios.create!(name: "Corr PF")
    [ @a, @b, @c ].each { |e| @portfolio.portfolio_entries.create!(etf: e, shares: 1) }

    rng = Random.new(7)
    days = (0...400).map { |i| Date.new(2024, 1, 1) + i }.reject { |d| d.saturday? || d.sunday? }
    world = days.each_with_object({}).with_index { |(d, h), i| h[d] = 100 * Math.exp(0.01 * Math.sin(i) + 0.002 * i + rng.rand(-0.02..0.02)) }
    twin = world.transform_values { |v| v * (1 + rng.rand(-0.0005..0.0005)) }
    gold = days.each_with_object({}) { |d, h| h[d] = 100 * Math.exp(rng.rand(-0.05..0.05)) }
    @history = FakeHistory.new("WRLD" => world, "WRLB" => twin, "GOLD" => gold)
  end

  test "flags near-duplicates and reports their holdings overlap" do
    r = InstrumentCorrelation.new(@portfolio, history: @history).call
    assert_equal "ok", r[:status]
    assert_equal %w[WRLD WRLB GOLD], r[:labels]
    dup = r[:near_duplicates].sole
    assert_equal %w[WRLD WRLB], [ dup[:a], dup[:b] ]
    assert_operator dup[:correlation], :>=, 0.95
    assert_equal 0.6, dup[:holdings_overlap]
    assert_equal "diversifying", r[:pairs].last[:verdict]
  end

  test "explicit refs and unresolved ones" do
    r = InstrumentCorrelation.new(@portfolio, refs: %w[WRLD GOLD nope-xyz], history: @history).call
    assert_equal %w[WRLD GOLD], r[:labels]
    assert_equal "nope-xyz", r[:unresolved].sole[:ref]
  end
end
