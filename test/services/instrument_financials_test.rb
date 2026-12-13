require "test_helper"

class InstrumentFinancialsTest < ActiveSupport::TestCase
  class FakeAnalytical
    attr_reader :payload

    def initialize(response) = @response = response

    def financials(payload)
      @payload = payload
      @response
    end
  end

  OK = { "status" => "ok", "ticker" => "AAPL", "source" => "sec", "name" => "Apple Inc.",
         "currency" => "USD", "frequency" => "annual",
         "periods" => [ { "period_end" => "2026-09-26", "revenue" => 478.8e9 } ],
         "ratios" => [ { "period_end" => "2026-09-26", "net_margin" => 0.276 } ],
         "summary" => { "revenue_cagr" => 0.085 }, "earnings" => [], "notes" => [] }.freeze

  setup do
    Asset.create!(identifier: "AAPL", name: "APPLE INC", asset_type: "Equity", yahoo_ticker: "AAPL")
  end

  test "passes identity, name and options upstream and returns the statements" do
    client = FakeAnalytical.new(OK)
    result = InstrumentFinancials.new("AAPL", frequency: "quarterly", periods: "8", source: "yahoo",
                                              client: client).call

    assert_equal "resolved", result[:status]
    assert_equal "sec", result[:source]
    assert_equal 478.8e9, result[:periods].first["revenue"]
    assert_equal({ identifier: "AAPL", security_type: "Equity", yahoo_ticker: "AAPL", name: "APPLE INC",
                   frequency: "quarterly", periods: 8, source: "yahoo" }, client.payload)
  end

  test "clamps and sanitizes options" do
    client = FakeAnalytical.new(OK)
    InstrumentFinancials.new("AAPL", frequency: "weekly", periods: 99, source: "bogus", client: client).call
    assert_equal [ "annual", 15, "auto" ], client.payload.values_at(:frequency, :periods, :source)
  end

  test "upstream not found becomes no_data with notes" do
    client = FakeAnalytical.new({ "status" => "not_found", "ticker" => "AAPL", "rate_limited" => false,
                                  "notes" => [ "company not found in SEC EDGAR; used Yahoo" ] })
    result = InstrumentFinancials.new("AAPL", client: client).call
    assert_equal "no_data", result[:status]
    assert_equal [ "company not found in SEC EDGAR; used Yahoo" ], result[:notes]
  end
end
