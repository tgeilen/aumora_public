require "test_helper"

class DemoPortfolioTest < ActiveSupport::TestCase
  test "builds one flagged demo portfolio per user from priced instruments" do
    provider = EtfProvider.create!(name: "iShares Demo")
    Etf.create!(ticker: "EUNL", name: "Core MSCI World", provider: provider, price_usd: 100, price_usd_at: Time.current)
    Asset.create!(identifier: "AAPL", name: "Apple", asset_type: "equity", price_usd: 200, price_usd_at: Time.current)
    user = User.create!(email: "demo@test.com", password: "password123", password_confirmation: "password123", confirmed_at: Time.current)
    real = user.portfolios.create!(name: "Real")

    demo = DemoPortfolio.new(user).call
    assert demo.demo?
    assert_equal 420, demo.portfolio_entries.sole.shares   # 42,000 / 100
    assert_equal 35, demo.portfolio_asset_entries.sole.shares # 7,000 / 200
    assert_equal demo, DemoPortfolio.new(user).call
    refute real.reload.demo?
  end
end
