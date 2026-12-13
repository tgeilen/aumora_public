require "test_helper"

class InstrumentInsightsTest < ActiveSupport::TestCase
  class FakeAnalytical
    attr_reader :payloads

    def insights(payloads)
      @payloads = payloads
      { "results" => payloads.map do |p|
        { "status" => "ok", "ticker" => p[:yahoo_ticker], "sector" => "Technology",
          "valuation" => { "series" => [ { "date" => "2026-01-01", "pe" => 30.0 } ],
                           "stats" => { "pe" => { "current" => 30.0, "median" => 25.0, "percentile" => 0.8 } } },
          "developments" => [ { "tone" => "positive", "title" => "Net cash position", "detail" => "…" } ],
          "peers" => { "group" => "sector", "sector" => "Technology", "group_size" => 40,
                       "metrics" => { "trailing_pe" => { "value" => 30.0, "median" => 22.0, "percentile" => 0.7 } } },
          "current" => { "trailing_pe" => 30.0 } }
      end }
    end

    def instruments_fundamentals(payloads)
      { "results" => payloads.map { |p| { "status" => "ok", "fundamentals" => {}, "profile" => {} } } }
    end
  end

  class FakePrices
    def fetch_historical(_ticker, from:, to: nil)
      [ { date: Date.new(2026, 1, 2), close: 100.0 }, { date: Date.new(2026, 2, 2), close: 110.0 } ]
    end
  end

  class FakeAi
    attr_reader :payload

    def analyze(payload)
      @payload = payload
      { "text" => "### Bottom line\nFine.", "model" => "fake" }
    end
  end

  setup do
    Asset.create!(identifier: "AAPL", name: "Apple", asset_type: "Equity", yahoo_ticker: "AAPL")
    Asset.create!(identifier: "MSFT", name: "Microsoft", asset_type: "Equity", yahoo_ticker: "MSFT")
  end

  test "batches resolved refs, passes names, keeps order and reports unknown refs" do
    client = FakeAnalytical.new
    result = InstrumentInsights.new(%w[MSFT AAPL NOPE_XYZ], client: client).call

    assert_equal %w[MSFT AAPL], result[:instruments].map { |x| x[:ref] }
    assert_equal "Microsoft", client.payloads.first[:name]
    assert_equal "MSFT", result[:instruments].first[:ticker]
    assert_equal [ "NOPE_XYZ" ], result[:unresolved].map { |u| u[:ref] }
  end

  test "rejects more than five refs" do
    assert_raises(ArgumentError) { InstrumentInsights.new(%w[A B C D E F]) }
  end

  test "analysis hands the AI condensed facts without chart series" do
    ai = FakeAi.new
    result = InstrumentAnalysis.new(%w[AAPL MSFT], from: Date.new(2026, 1, 1), ai_client: ai,
                                    client: FakeAnalytical.new, price_client: FakePrices.new).call

    assert_equal "ok", result[:status]
    assert_includes result[:text], "Bottom line"
    facts = ai.payload[:facts]
    aapl = facts[:instruments].first
    assert_equal({ "current" => 30.0, "median" => 25.0, "percentile" => 0.8 }, aapl[:valuation_vs_own_history]["pe"])
    assert_equal 0.7, aapl[:sector_percentiles][:metrics]["trailing_pe"]["percentile"]
    assert_not_includes ai.payload.to_json, "series"
    assert facts[:comparison_window][:from].present?
  end
end
