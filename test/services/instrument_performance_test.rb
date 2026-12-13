require "test_helper"

class InstrumentPerformanceTest < ActiveSupport::TestCase
  class FakeYahoo
    def fetch_historical(_ticker, from:, to: nil)
      [ { date: Date.new(2024, 1, 1), close: 100.0 },
       { date: Date.new(2024, 6, 1), close: 125.0 } ]
    end
  end

  setup do
    @provider = EtfProvider.create!(name: "iShares Test")
    @etf = Etf.create!(ticker: "TEST", name: "Test ETF", provider: @provider,
                       price_usd: 100, price_usd_at: Time.current, yahoo_ticker: "TEST.DE")
    @aapl = Asset.create!(identifier: "AAPL", name: "Apple", asset_type: "Equity",
                          industry: "Technology", country: "United States",
                          price_usd: 200, price_usd_at: Time.current, yahoo_ticker: "AAPL")
    @msft = Asset.create!(identifier: "MSFT", name: "Microsoft", asset_type: "Equity",
                          price_usd: 400, price_usd_at: Time.current, yahoo_ticker: "MSFT")
    EtfHolding.create!(etf: @etf, asset: @aapl, weight: 0.6, as_of_date: Date.current)
    EtfHolding.create!(etf: @etf, asset: @msft, weight: 0.4, as_of_date: Date.current)
  end

  test "resolves a stock and returns its series + return" do
    result = InstrumentPerformance.new("AAPL", client: FakeYahoo.new).call
    assert_equal "resolved", result[:status]
    assert_equal "asset", result[:type]
    assert_equal 2, result[:series].size
    assert_in_delta 0.25, result[:return_pct], 0.0001 # 100 -> 125
  end

  test "computes annualized return, volatility and drawdown over a long window" do
    # Two years of trading days: 100 -> 150 -> 90 (a 40% drawdown) -> 121.
    closes = Array.new(250) { |i| 100 + 50.0 * i / 249 } +
             Array.new(125) { |i| 150 - 60.0 * i / 124 } +
             Array.new(125) { |i| 90 + 31.0 * i / 124 }
    start = Date.new(2023, 1, 2)
    bars = closes.each_with_index.map { |c, i| { date: start + (i * 730.0 / 499).round, close: c } }
    client = Struct.new(:bars) { def fetch_historical(*, **) = bars }.new(bars)

    result = InstrumentPerformance.new("AAPL", from: start, client: client).call
    assert_in_delta 0.21, result[:return_pct], 1e-6
    assert_in_delta 1.21**(365.25 / 730) - 1, result[:annualized_return], 1e-4
    assert_in_delta(-0.40, result[:max_drawdown], 1e-6)
    assert result[:annualized_volatility].positive?
    assert_equal 500, result[:series].size # under the chart cap: untouched
  end

  test "thins long series for the chart but keeps the endpoints" do
    start = Date.new(2010, 1, 1)
    bars = Array.new(2_000) { |i| { date: start + i, close: 100.0 + i } }
    client = Struct.new(:bars) { def fetch_historical(*, **) = bars }.new(bars)

    result = InstrumentPerformance.new("AAPL", from: start, client: client).call
    assert_operator result[:series].size, :<=, InstrumentPerformance::MAX_CHART_POINTS + 1
    assert_equal start.to_s, result[:series].first[:date]
    assert_equal (start + 1_999).to_s, result[:series].last[:date]
    assert_in_delta 2099.0 / 100 - 1, result[:return_pct], 1e-6 # stats from the full series
  end

  test "short windows report no annualized return" do
    assert_nil InstrumentPerformance.new("AAPL", client: FakeYahoo.new).call[:annualized_return]
  end

  test "resolves an ETF by ticker" do
    result = InstrumentPerformance.new("TEST", client: FakeYahoo.new).call
    assert_equal "resolved", result[:status]
    assert_equal "etf", result[:type]
    assert_equal "TEST.DE", result[:ticker]
  end

  test "unknown ref is reported, not guessed" do
    result = InstrumentPerformance.new("Nonexistent Corp", client: FakeYahoo.new).call
    assert_equal "unknown", result[:status].to_s
    assert_nil result[:series]
  end

  test "ETF top holdings sorted by weight" do
    result = EtfTopHoldings.new("TEST").call
    assert_equal "resolved", result[:status]
    assert_equal "TEST", result[:ticker]
    assert_equal %w[AAPL MSFT], result[:holdings].map { |h| h[:identifier] }
    assert_in_delta 0.6, result[:holdings].first[:weight], 0.0001
  end

  test "ETF top holdings unknown ref" do
    result = EtfTopHoldings.new("NOPE").call
    assert_equal "unknown", result[:status].to_s
  end
end
