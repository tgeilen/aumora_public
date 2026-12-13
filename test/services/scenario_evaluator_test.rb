require "test_helper"

class ScenarioEvaluatorTest < ActiveSupport::TestCase
  setup do
    @provider = EtfProvider.create!(name: "iShares Test")
    @etf = Etf.create!(ticker: "TEST", name: "Test ETF", provider: @provider,
                       price_usd: 100, price_usd_at: Time.current)

    @aapl = Asset.create!(identifier: "AAPL", name: "Apple", asset_type: "Equity",
                          industry: "Technology", country: "United States",
                          price_usd: 200, price_usd_at: Time.current)
    @msft = Asset.create!(identifier: "MSFT", name: "Microsoft", asset_type: "Equity",
                          industry: "Technology", country: "United States",
                          price_usd: 400, price_usd_at: Time.current)
    EtfHolding.create!(etf: @etf, asset: @aapl, weight: 0.6, as_of_date: Date.current)
    EtfHolding.create!(etf: @etf, asset: @msft, weight: 0.4, as_of_date: Date.current)

    @googl = Asset.create!(identifier: "GOOGL", name: "Alphabet", asset_type: "Equity",
                           industry: "Communication", country: "United States",
                           price_usd: 150, price_usd_at: Time.current)

    @user = User.create!(email: "scenario@test.com", password: "password123",
                         password_confirmation: "password123", confirmed_at: Time.current)
    @portfolio = @user.portfolios.create!(name: "Scenario PF")
    @portfolio.portfolio_entries.create!(etf: @etf, shares: 10)         # ETF value = 1000
    @portfolio.portfolio_asset_entries.create!(asset: @googl, shares: 4) # direct value = 600
    # Total = 1600. Look-through: AAPL 600 + MSFT 400 (ETF), GOOGL 600 (direct).
  end

  def evaluate(mutations)
    ScenarioEvaluator.new(@portfolio, mutations).call
  end

  test "base view reflects the unchanged portfolio" do
    result = evaluate([])
    assert_in_delta 1600.0, result[:base][:total_value], 0.01
    assert_in_delta 1600.0, result[:scenario][:total_value], 0.01
    assert_in_delta 0.0, result[:diff][:totals][:delta], 0.01
  end

  test "buying more of a held ETF lifts its value and tech exposure" do
    result = evaluate([ { action: "buy", kind: "etf", ref: "TEST", shares: 5 } ])

    assert_in_delta 2100.0, result[:scenario][:total_value], 0.01
    assert_in_delta 500.0,  result[:diff][:totals][:delta], 0.01

    changed = result[:diff][:positions][:changed].find { |c| c[:identifier] == "TEST" }
    assert_equal 10.0, changed[:shares][:base]
    assert_equal 15.0, changed[:shares][:scenario]

    tech = result[:diff][:sectors].find { |s| s[:name] == "Technology" }
    assert_in_delta 0.625, tech[:base_weight], 0.001
    assert_operator tech[:delta], :>, 0  # tech exposure rises
  end

  test "selling a direct holding removes it" do
    result = evaluate([ { action: "sell", kind: "asset", ref: "GOOGL", all: true } ])

    assert_in_delta 1000.0, result[:scenario][:total_value], 0.01
    removed = result[:diff][:positions][:removed]
    assert_equal [ "GOOGL" ], removed.map { |r| r[:identifier] }
    assert_equal "resolved", result[:resolution].first[:status].to_s
  end

  test "resize to a target value sets shares from price" do
    result = evaluate([ { action: "resize", kind: "etf", ref: "TEST", to_value: 500 } ])
    changed = result[:diff][:positions][:changed].find { |c| c[:identifier] == "TEST" }
    assert_equal 5.0, changed[:shares][:scenario] # 500 / 100
  end

  test "replace swaps one holding for another at equal value" do
    result = evaluate([ { action: "replace", kind: "asset", from_ref: "GOOGL", to_ref: "AAPL" } ])

    # GOOGL (600) removed; AAPL bought as a direct holding with the freed 600 -> 3 shares @200.
    assert_in_delta 1600.0, result[:scenario][:total_value], 0.01
    added = result[:diff][:positions][:added].find { |a| a[:identifier] == "AAPL" }
    assert_equal "asset", added[:kind]
    assert_in_delta 3.0, added[:shares], 0.001
    assert_equal "resolved", result[:resolution].first[:status].to_s
  end

  test "unknown instrument is reported, not guessed" do
    result = evaluate([ { action: "buy", kind: "etf", ref: "NOPE", shares: 1 } ])
    assert_equal "unknown", result[:resolution].first[:status].to_s
    assert_in_delta 1600.0, result[:scenario][:total_value], 0.01 # nothing applied
  end

  test "monetary values are scaled to the display currency, weights unchanged" do
    usd = ScenarioEvaluator.new(@portfolio, [ { action: "buy", kind: "etf", ref: "TEST", shares: 5 } ]).call
    eur = ScenarioEvaluator.new(@portfolio, [ { action: "buy", kind: "etf", ref: "TEST", shares: 5 } ],
                                currency: "EUR", rate: 0.5).call

    assert_equal "EUR", eur[:currency]
    assert_equal "EUR", eur[:scenario][:currency]
    # Values halved at rate 0.5; weights identical to the USD run.
    assert_in_delta usd[:scenario][:total_value] * 0.5, eur[:scenario][:total_value], 0.01
    assert_in_delta usd[:diff][:totals][:delta] * 0.5,  eur[:diff][:totals][:delta], 0.01

    usd_tech = usd[:diff][:sectors].find { |s| s[:name] == "Technology" }
    eur_tech = eur[:diff][:sectors].find { |s| s[:name] == "Technology" }
    assert_in_delta usd_tech[:delta], eur_tech[:delta], 1e-6
  end

  test "ambiguous reference returns candidates instead of applying" do
    Asset.create!(identifier: "BNC1", name: "Banco Uno", asset_type: "Equity", price_usd: 10, price_usd_at: Time.current)
    Asset.create!(identifier: "BNC2", name: "Banco Dos", asset_type: "Equity", price_usd: 10, price_usd_at: Time.current)

    result = evaluate([ { action: "buy", kind: "asset", ref: "Banco", value: 100 } ])
    res = result[:resolution].first
    assert_equal "ambiguous", res[:status].to_s
    assert_operator res[:candidates].size, :>=, 2
    assert_in_delta 1600.0, result[:scenario][:total_value], 0.01
  end
end
