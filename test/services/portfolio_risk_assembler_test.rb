require "test_helper"

class PortfolioRiskAssemblerTest < ActiveSupport::TestCase
  # Stub stand-in for YahooFinance::Client: returns canned daily bars per symbol.
  class FakeYahoo
    def initialize(series_by_symbol)
      @series = series_by_symbol
    end

    def fetch_historical(symbol, from:)
      @series.fetch(symbol, [])
    end
  end

  setup do
    Rails.cache.clear
    @provider = EtfProvider.create!(name: "iShares Test")
    @etf = Etf.create!(ticker: "TEST", name: "Test ETF", provider: @provider,
                       yahoo_ticker: "TEST.DE", price_usd: 100, price_usd_at: Time.current)
    @asset = Asset.create!(identifier: "GOOGL", name: "Alphabet", asset_type: "Equity",
                           yahoo_ticker: "GOOGL", price_usd: 150, price_usd_at: Time.current)

    @user = User.create!(email: "risk@test.com", password: "password123",
                         password_confirmation: "password123", confirmed_at: Time.current)
    @portfolio = @user.portfolios.create!(name: "Risk PF")
    @portfolio.portfolio_entries.create!(etf: @etf, shares: 10)         # value = 1000
    @portfolio.portfolio_asset_entries.create!(asset: @asset, shares: 4) # value = 600
    # Total = 1600 → ETF weight 0.625, asset weight 0.375
  end

  def bars(*pairs)
    pairs.map { |date, close| { date: Date.parse(date), close: close } }
  end

  test "assembles positions with current weights, mapped series, and params" do
    fake = FakeYahoo.new(
      "TEST.DE" => bars([ "2024-01-02", 100.0 ], [ "2024-01-03", 101.0 ]),
      "GOOGL"   => bars([ "2024-01-02", 150.0 ], [ "2024-01-03", 152.0 ]),
      "ACWI"    => bars([ "2024-01-02", 90.0 ],  [ "2024-01-03", 90.5 ])
    )

    payload = PortfolioRiskAssembler.new(@portfolio, client: fake).call

    assert_equal "MSCI ACWI", payload[:benchmark_name]
    assert_equal 0.04, payload[:risk_free_rate]
    assert_equal [ 1, 3 ], payload[:windows]
    assert_equal({ "2024-01-02" => 90.0, "2024-01-03" => 90.5 }, payload[:benchmark_series])

    assert_equal 2, payload[:positions].size
    etf = payload[:positions].find { |p| p[:identifier] == "TEST.DE" }
    asset = payload[:positions].find { |p| p[:identifier] == "GOOGL" }

    assert_in_delta 0.625, etf[:weight], 1e-9
    assert_in_delta 0.375, asset[:weight], 1e-9
    assert_equal({ "2024-01-02" => 100.0, "2024-01-03" => 101.0 }, etf[:series])
    assert_in_delta 1.0, payload[:positions].sum { |p| p[:weight] }, 1e-9
  end

  test "falls back to iShares NAV history when Yahoo returns nothing for an ETF" do
    EtfPriceHistory.create!(etf: @etf, date: Date.parse("2024-02-01"), nav: 102.0, currency: "USD")
    EtfPriceHistory.create!(etf: @etf, date: Date.parse("2024-02-02"), nav: 103.5, currency: "USD")

    fake = FakeYahoo.new("GOOGL" => bars([ "2024-02-01", 150.0 ])) # ETF + benchmark return []

    payload = PortfolioRiskAssembler.new(@portfolio, client: fake).call

    etf = payload[:positions].find { |p| p[:identifier] == "TEST.DE" }
    assert_equal({ "2024-02-01" => 102.0, "2024-02-02" => 103.5 }, etf[:series])
  end

  test "returns empty positions when portfolio has no value" do
    empty = @user.portfolios.create!(name: "Empty PF")
    payload = PortfolioRiskAssembler.new(empty, client: FakeYahoo.new({})).call
    assert_empty payload[:positions]
  end

  test "fingerprint is stable across instances but changes when a holding is added or removed" do
    base = PortfolioRiskAssembler.new(@portfolio).fingerprint
    assert_equal base, PortfolioRiskAssembler.new(@portfolio).fingerprint, "same composition → same fingerprint"

    other = Asset.create!(identifier: "MSFT", name: "Microsoft", asset_type: "Equity",
                          yahoo_ticker: "MSFT", price_usd: 400, price_usd_at: Time.current)
    added_entry = @portfolio.portfolio_asset_entries.create!(asset: other, shares: 1)
    assert_not_equal base, PortfolioRiskAssembler.new(@portfolio.reload).fingerprint, "adding a holding changes fingerprint"

    added_entry.destroy
    assert_equal base, PortfolioRiskAssembler.new(@portfolio.reload).fingerprint, "removing it restores the fingerprint"
  end

  test "fingerprint ignores weight/share changes (price drift must not bust the cache)" do
    base = PortfolioRiskAssembler.new(@portfolio).fingerprint
    @portfolio.portfolio_entries.first.update!(shares: 99)
    assert_equal base, PortfolioRiskAssembler.new(@portfolio.reload).fingerprint
  end
end
