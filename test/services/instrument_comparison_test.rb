require "test_helper"

class InstrumentComparisonTest < ActiveSupport::TestCase
  # AAPL starts a month earlier than MSFT; the comparison must rebase both to
  # MSFT's first date so the returns cover the same window.
  class FakePrices
    SERIES = {
      "AAPL" => [ [ "2026-01-02", 100.0 ], [ "2026-02-02", 110.0 ], [ "2026-03-02", 121.0 ] ],
      "MSFT" => [ [ "2026-02-02", 200.0 ], [ "2026-03-02", 180.0 ] ]
    }.freeze

    def fetch_historical(ticker, from:, to: nil)
      SERIES.fetch(ticker).map { |d, c| { date: Date.parse(d), close: c } }
    end
  end

  class FakeAnalytical
    attr_reader :payloads

    def instruments_fundamentals(payloads)
      @payloads = payloads
      { "results" => payloads.map { |p| { "status" => "ok", "ticker" => p[:yahoo_ticker],
                                          "fundamentals" => { "trailing_pe" => p[:yahoo_ticker].size * 10.0 },
                                          "profile" => { "price" => 1.0, "beta" => nil } } } }
    end
  end

  class DownAnalytical
    def instruments_fundamentals(_) = raise(AnalyticalClient::Error, "down")
  end

  setup do
    Asset.create!(identifier: "AAPL", name: "Apple", asset_type: "Equity", yahoo_ticker: "AAPL")
    Asset.create!(identifier: "MSFT", name: "Microsoft", asset_type: "Equity", yahoo_ticker: "MSFT")
  end

  def compare(refs, client: FakeAnalytical.new)
    InstrumentComparison.new(refs, from: Date.new(2026, 1, 1), to: Date.new(2026, 3, 31),
                                   client: client, price_client: FakePrices.new).call
  end

  test "compares fundamentals and rebases performance to the common window" do
    result = compare(%w[AAPL MSFT])
    aapl, msft = result[:instruments]

    assert_equal "2026-02-02", result[:common_start]
    assert_in_delta 0.21, aapl[:performance][:return_pct], 1e-6   # own full window
    assert_in_delta 0.10, aapl[:return_common_window], 1e-6       # 110 -> 121
    assert_in_delta(-0.10, msft[:return_common_window], 1e-6)
    assert_equal 40.0, aapl[:fundamentals]["trailing_pe"]
    assert_equal({ "price" => 1.0 }, aapl[:profile])
    assert_equal [ { date: "2026-02-02", "AAPL" => 0.0, "MSFT" => 0.0 },
                  { date: "2026-03-02", "AAPL" => 0.1, "MSFT" => -0.1 } ], result[:chart][:points]
    refute aapl.key?(:series)
  end

  test "unresolved refs are reported alongside the resolved ones" do
    result = compare([ "AAPL", "MSFT", "Nonexistent Corp" ])
    assert_equal 2, result[:instruments].size
    assert_equal "Nonexistent Corp", result[:unresolved].first[:ref]
    assert_equal "unknown", result[:unresolved].first[:status].to_s
  end

  test "a down analytical service still returns the performance comparison" do
    result = compare(%w[AAPL MSFT], client: DownAnalytical.new)
    assert_nil result[:instruments].first[:fundamentals]
    assert_in_delta 0.10, result[:instruments].first[:return_common_window], 1e-6
  end

  test "rejects fewer than two or more than five refs" do
    assert_raises(ArgumentError) { compare(%w[AAPL]) }
    assert_raises(ArgumentError) { compare(%w[A B C D E F]) }
    assert_raises(ArgumentError) { compare(%w[AAPL aapl AAPL].map(&:upcase)) } # dupes collapse
  end
end
