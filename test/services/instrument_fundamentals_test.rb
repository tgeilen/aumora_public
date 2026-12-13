require "test_helper"

class InstrumentFundamentalsTest < ActiveSupport::TestCase
  class FakeAnalytical
    attr_reader :payloads

    def initialize(response) = (@response = response; @payloads = [])

    def instrument_fundamentals(payload)
      @payloads << payload
      @response
    end
  end

  OK = { "status" => "ok", "ticker" => "AAPL", "source" => "live", "as_of" => "2026-11-29T10:00:00+00:00",
         "fundamentals" => { "trailing_pe" => 31.2, "forward_pe" => nil },
         "profile" => { "price" => 230.0, "currency" => "USD", "sector" => nil } }.freeze

  setup do
    provider = EtfProvider.create!(name: "iShares Test")
    @etf = Etf.create!(ticker: "TEST", name: "Test ETF", provider: provider, yahoo_ticker: "TEST.DE")
    Asset.create!(identifier: "AAPL", name: "Apple", asset_type: "Equity", industry: "IT",
                  country: "United States", yahoo_ticker: "AAPL")
    Asset.create!(identifier: "MTX_DE", name: "MTU Aero Engines", asset_type: "Equity")
  end

  test "returns live fundamentals for a stock" do
    client = FakeAnalytical.new(OK)
    result = InstrumentFundamentals.new("AAPL", client: client).call

    assert_equal "resolved", result[:status]
    assert_equal "asset", result[:type]
    assert_equal 31.2, result[:fundamentals]["trailing_pe"]
    assert_equal({ "price" => 230.0, "currency" => "USD" }, result[:profile]) # nils dropped
    assert_equal "IT", result[:sector]
    assert_equal({ identifier: "AAPL", security_type: "Equity", yahoo_ticker: "AAPL" }, client.payloads.first)
  end

  test "an unpriced asset leaves ticker resolution to the analytical service" do
    client = FakeAnalytical.new(OK)
    InstrumentFundamentals.new("MTX_DE", client: client).call
    assert_equal({ identifier: "MTX_DE", security_type: "Equity", yahoo_ticker: nil }, client.payloads.first)
  end

  test "an ETF sends its Yahoo ticker" do
    client = FakeAnalytical.new(OK)
    result = InstrumentFundamentals.new("TEST", client: client).call
    assert_equal "etf", result[:type]
    assert_equal "TEST.DE", client.payloads.first[:yahoo_ticker]
  end

  test "no data upstream is reported, not invented" do
    client = FakeAnalytical.new({ "status" => "not_found", "ticker" => "AAPL", "rate_limited" => true })
    result = InstrumentFundamentals.new("AAPL", client: client).call
    assert_equal "no_data", result[:status]
    assert_equal "not_found", result[:reason]
    assert result[:rate_limited]
    assert_nil result[:fundamentals]
  end

  test "unknown ref never calls upstream" do
    client = FakeAnalytical.new(OK)
    result = InstrumentFundamentals.new("Nonexistent Corp", client: client).call
    assert_equal "unknown", result[:status].to_s
    assert_empty client.payloads
  end
end
