require "test_helper"

class CategoryMembersTest < ActiveSupport::TestCase
  test "lists the biggest look-through holdings per sector and country" do
    provider = EtfProvider.create!(name: "iShares Cat")
    etf = Etf.create!(ticker: "CATW", name: "Cat World", provider: provider, price_usd: 100)
    apple = Asset.create!(identifier: "CAAPL", name: "Apple", asset_type: "equity", industry: "Technology", country: "US")
    sap = Asset.create!(identifier: "CSAP", name: "SAP", asset_type: "equity", industry: "Technology", country: "DE")
    etf.holdings.create!(asset: apple, weight: 0.6, as_of_date: Date.current)
    etf.holdings.create!(asset: sap, weight: 0.4, as_of_date: Date.current)
    direct = Asset.create!(identifier: "CMSFT", name: "Microsoft", asset_type: "equity", price_usd: 100, industry: "Technology", country: "US")
    user = User.create!(email: "cat@test.com", password: "password123", password_confirmation: "password123", confirmed_at: Time.current)
    portfolio = user.portfolios.create!(name: "Cat PF")
    portfolio.portfolio_entries.create!(etf: etf, shares: 3)          # 300
    portfolio.portfolio_asset_entries.create!(asset: direct, shares: 1) # 100

    m = Portfolio.includes(portfolio_entries: :etf, portfolio_asset_entries: :asset).find(portfolio.id).category_members(limit: 2)
    assert_equal %w[CAAPL CSAP], m[:industries]["Technology"].map { |a| a[:identifier] }
    assert_in_delta 0.45, m[:industries]["Technology"].first[:weight], 1e-6 # 0.6 × 0.75
    assert_equal %w[CAAPL CMSFT], m[:countries]["US"].map { |a| a[:identifier] }
  end
end
