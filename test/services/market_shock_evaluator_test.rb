require "test_helper"

class MarketShockEvaluatorTest < ActiveSupport::TestCase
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

    @user = User.create!(email: "shock@test.com", password: "password123",
                         password_confirmation: "password123", confirmed_at: Time.current)
    @portfolio = @user.portfolios.create!(name: "Shock PF")
    @portfolio.portfolio_entries.create!(etf: @etf, shares: 10)         # ETF value = 1000
    @portfolio.portfolio_asset_entries.create!(asset: @googl, shares: 4) # direct value = 600
    # Total = 1600. Look-through: AAPL 600 + MSFT 400 (ETF), GOOGL 600 (direct).
  end

  def shock(shocks)
    MarketShockEvaluator.new(@portfolio, shocks).call
  end

  test "no shocks leaves the portfolio unchanged" do
    result = shock([])
    assert_in_delta 1600.0, result[:base][:total_value], 0.01
    assert_in_delta 0.0, result[:diff][:totals][:delta], 0.01
  end

  test "sector shock revalues only that sector" do
    result = shock([ { target: "sector", ref: "Technology", pct: -10 } ])

    # Tech look-through = AAPL 600 + MSFT 400 = 1000; -10% => -100.
    assert_in_delta 1500.0, result[:scenario][:total_value], 0.01
    assert_in_delta(-100.0, result[:diff][:totals][:delta], 0.01)

    tech = result[:diff][:sectors].find { |s| s[:name] == "Technology" }
    assert_in_delta 0.625, tech[:base_weight], 0.001     # 1000/1600
    assert_in_delta 0.600, tech[:scenario_weight], 0.001 # 900/1500
    assert_equal "resolved", result[:resolution].first[:status].to_s
  end

  test "single-security shock moves just that name" do
    result = shock([ { target: "security", ref: "AAPL", pct: -20 } ])
    # AAPL look-through = 600; -20% => -120.
    assert_in_delta 1480.0, result[:scenario][:total_value], 0.01
    mover = result[:diff][:top_holdings].find { |m| m[:identifier] == "AAPL" }
    assert_operator mover[:delta], :<, 0
  end

  test "ETF shock scales its NAV and every constituent" do
    result = shock([ { target: "etf", ref: "TEST", pct: -10 } ])
    # ETF 1000 -> 900; total 1600 -> 1500. GOOGL (direct) untouched.
    assert_in_delta 1500.0, result[:scenario][:total_value], 0.01
    assert_in_delta(-100.0, result[:diff][:totals][:delta], 0.01)
  end

  test "position returns show each held position's move under the shock" do
    result = shock([ { target: "sector", ref: "Technology", pct: -10 } ])
    rows = result[:position_returns]

    # TEST ETF (100% tech look-through) drops 10%; GOOGL (Communication) holds.
    test_etf = rows.find { |r| r[:identifier] == "TEST" }
    assert_equal "etf", test_etf[:kind]
    assert_in_delta(-0.10, test_etf[:return_pct], 0.0001)
    assert_in_delta 1000.0, test_etf[:value_before], 0.01
    assert_in_delta 900.0,  test_etf[:value_after], 0.01

    googl = rows.find { |r| r[:identifier] == "GOOGL" }
    assert_in_delta 0.0, googl[:return_pct], 0.0001
  end

  test "changes are applied before the shock (shock the adjusted portfolio)" do
    # Sell the direct GOOGL first (adjusted book = just the TEST ETF, €1000),
    # then shock Technology -10% (the ETF is 100% tech) -> €900.
    result = MarketShockEvaluator.new(
      @portfolio,
      [ { target: "sector", ref: "Technology", pct: -10 } ],
      changes: [ { action: "sell", kind: "asset", ref: "GOOGL", all: true } ]
    ).call

    assert_in_delta 1000.0, result[:base][:total_value], 0.01     # adjusted base
    assert_in_delta 900.0,  result[:scenario][:total_value], 0.01 # after the shock
    statuses = result[:resolution].map { |r| r[:status].to_s }
    assert_includes statuses, "resolved" # both the sell and the shock resolved
  end

  test "unknown sector is reported with available sectors, nothing applied" do
    result = shock([ { target: "sector", ref: "Energy", pct: -30 } ])
    res = result[:resolution].first
    assert_equal "unknown", res[:status].to_s
    assert_includes res[:candidates], "Technology"
    assert_in_delta 1600.0, result[:scenario][:total_value], 0.01
  end

  test "currency rate scales shocked values, weights unchanged" do
    usd = MarketShockEvaluator.new(@portfolio, [ { target: "sector", ref: "Technology", pct: -10 } ]).call
    eur = MarketShockEvaluator.new(@portfolio, [ { target: "sector", ref: "Technology", pct: -10 } ],
                                   currency: "EUR", rate: 0.5).call

    assert_equal "EUR", eur[:scenario][:currency]
    assert_in_delta usd[:scenario][:total_value] * 0.5, eur[:scenario][:total_value], 0.01
    usd_tech = usd[:diff][:sectors].find { |s| s[:name] == "Technology" }
    eur_tech = eur[:diff][:sectors].find { |s| s[:name] == "Technology" }
    assert_in_delta usd_tech[:scenario_weight], eur_tech[:scenario_weight], 1e-6
  end
end
