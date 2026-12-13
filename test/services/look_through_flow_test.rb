require "test_helper"

class LookThroughFlowTest < ActiveSupport::TestCase
  test "positions flow into their biggest look-through companies, the rest pooled" do
    provider = EtfProvider.create!(name: "iShares Flow")
    etf = Etf.create!(ticker: "WRLD", name: "World", provider: provider, price_usd: 100, price_usd_at: Time.current)
    apple = Asset.create!(identifier: "AAPL", name: "APPLE INC", asset_type: "equity", price_usd: 200, price_usd_at: Time.current)
    msft = Asset.create!(identifier: "MSFT", name: "MICROSOFT", asset_type: "equity", price_usd: 400, price_usd_at: Time.current)
    tiny = Asset.create!(identifier: "TINY", name: "TINY CO", asset_type: "equity", price_usd: 10, price_usd_at: Time.current)
    { apple => 0.5, msft => 0.3, tiny => 0.2 }.each { |a, w| EtfHolding.create!(etf: etf, asset: a, weight: w, as_of_date: Date.current) }

    user = User.create!(email: "flow@test.com", password: "password123")
    portfolio = user.portfolios.create!(name: "Flow")
    portfolio.portfolio_entries.create!(etf: etf, shares: 10, purchase_price: 100)          # 1,000
    portfolio.portfolio_asset_entries.create!(asset: apple, shares: 1, purchase_price: 200) # 200

    flow = portfolio.reload.look_through_flow(top: 2)

    assert_in_delta 1200, flow[:total_value], 0.01
    assert_equal [ "WRLD", "AAPL" ], flow[:sources].map { |s| s[:label] }
    assert_equal [ "AAPL", "MSFT", "OTHER" ], flow[:targets].map { |t| t[:id] }

    apple_target = flow[:targets].first
    assert_in_delta 700, apple_target[:value], 0.01 # 500 via the fund + 200 direct
    assert_in_delta 200, apple_target[:direct_value], 0.01
    assert_equal 2, apple_target[:positions]
    assert_in_delta 200, flow[:targets].last[:value], 0.01
    assert_equal 1, flow[:other_count]
    assert_in_delta flow[:total_value], flow[:links].sum { |l| l[:value] }, 0.01
  end
end
