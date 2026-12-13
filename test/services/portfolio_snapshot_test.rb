require "test_helper"

class PortfolioSnapshotTest < ActiveSupport::TestCase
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

    @user = User.create!(email: "snap@test.com", password: "password123",
                         password_confirmation: "password123", confirmed_at: Time.current)
    @portfolio = @user.portfolios.create!(name: "Snap PF")
    @portfolio.portfolio_entries.create!(etf: @etf, shares: 10)        # ETF value = 1000
    @portfolio.portfolio_asset_entries.create!(asset: @googl, shares: 4) # direct value = 600
    # Total = 1600. Look-through: AAPL 600, MSFT 400 (via ETF), GOOGL 600 (direct).
  end

  def snapshot
    PortfolioSnapshot.new(@portfolio).to_h
  end

  test "includes schema version and base currency" do
    s = snapshot
    assert_equal PortfolioSnapshot::SCHEMA_VERSION, s[:schema_version]
    assert_equal "USD", s[:base_currency]
    assert_equal @portfolio.id, s[:portfolio][:id]
  end

  test "totals reflect combined ETF and direct value" do
    t = snapshot[:totals]
    assert_in_delta 1600.0, t[:total_value], 0.01
    assert_in_delta 1000.0, t[:etf_value], 0.01
    assert_in_delta 600.0,  t[:asset_value], 0.01
    assert_equal 1, t[:etf_position_count]
    assert_equal 1, t[:asset_position_count]
    assert_equal 3, t[:look_through_security_count]
  end

  test "positions list direct holdings the user entered" do
    p = snapshot[:positions]
    assert_equal 1, p[:etfs].size
    assert_equal "TEST", p[:etfs].first[:ticker]
    assert_equal 1, p[:assets].size
    assert_equal "GOOGL", p[:assets].first[:identifier]
  end

  test "look-through securities are sorted by value and weighted to total" do
    securities = snapshot[:look_through][:securities]
    assert_equal 3, securities.size
    assert_equal %w[AAPL GOOGL MSFT].sort, securities.map { |x| x[:identifier] }.sort

    msft = securities.find { |x| x[:identifier] == "MSFT" }
    assert_in_delta 400.0, msft[:value], 0.01
    assert_in_delta 0.25, msft[:weight], 0.0001
    assert_equal "Technology", msft[:sector]
    assert_equal "United States", msft[:country]
    assert_equal({}, msft[:enrichment])

    # sorted descending by value (AAPL & GOOGL at 600 come before MSFT at 400)
    assert_equal 400.0, securities.last[:value]

    total_weight = securities.sum { |x| x[:weight] }
    assert_in_delta 1.0, total_weight, 0.0001
  end

  test "sector and country breakdowns are weighted fractions" do
    lt = snapshot[:look_through]
    tech = lt[:sectors].find { |x| x[:name] == "Technology" }
    assert_in_delta 0.625, tech[:weight], 0.0001 # AAPL+MSFT via ETF = 1000/1600
    us = lt[:countries].find { |x| x[:name] == "United States" }
    assert_in_delta 1.0, us[:weight], 0.0001
  end

  test "provenance reserves not_loaded enrichment slots" do
    prov = snapshot[:provenance]
    assert_includes prov[:holdings][:sources], "iShares Test"
    assert_equal Date.current.to_s, prov[:holdings][:as_of]
    PortfolioSnapshot::ENRICHMENT_CATEGORIES.each do |cat|
      assert_equal "not_loaded", prov[:enrichment][cat]
    end
  end

  test "data quality reports coverage and completeness" do
    dq = snapshot[:data_quality]
    coverage = dq[:etf_weight_coverage].first
    assert_equal "TEST", coverage[:ticker]
    assert_in_delta 1.0, coverage[:resolved_weight], 0.0001 # 0.6 + 0.4
    assert_equal 0, dq[:securities_missing_price]
    assert_equal 0, dq[:securities_missing_sector]
    assert_equal 0, dq[:securities_missing_country]
  end

  test "handles an empty portfolio without error" do
    empty = @user.portfolios.create!(name: "Empty PF")
    s = PortfolioSnapshot.new(empty).to_h
    assert_equal 0.0, s[:totals][:total_value]
    assert_empty s[:look_through][:securities]
    assert_empty s[:data_quality][:etf_weight_coverage]
  end

  # --- to_ai_context (ROADMAP.md M3) ---

  test "ai context carries totals, provenance and data quality" do
    ctx = PortfolioSnapshot.new(@portfolio).to_ai_context
    assert_in_delta 1600.0, ctx[:totals][:total_value], 0.01
    assert_equal 3, ctx[:look_through_security_count]
    assert_includes ctx[:provenance][:holdings][:sources], "iShares Test"
    assert ctx.key?(:data_quality)
  end

  test "ai context condenses to the top holdings only" do
    ctx = PortfolioSnapshot.new(@portfolio).to_ai_context(top_n: 2)
    assert_equal 2, ctx[:top_holdings].size
    assert_equal 2, ctx[:top_holdings_shown]
    # Sorted by value: GOOGL (600) and AAPL (600) lead; the long tail is dropped.
    assert_equal 3, ctx[:look_through_security_count]
    # Top holdings keep only the narration-relevant fields.
    assert_equal %i[identifier name security_type sector country value weight].sort,
                 ctx[:top_holdings].first.keys.sort
  end
end
