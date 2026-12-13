require "test_helper"

class HoldingsPerformanceTest < ActiveSupport::TestCase
  test "rebases each holding to the window start on the portfolio's dates" do
    asset = Asset.create!(identifier: "HPX", name: "HP Co", asset_type: "equity", yahoo_ticker: "HPX", price_usd: 12)
    user = User.create!(email: "hp@test.com", password: "password123", password_confirmation: "password123", confirmed_at: Time.current)
    portfolio = user.portfolios.create!(name: "HP PF")
    portfolio.portfolio_asset_entries.create!(asset: asset, shares: 1)

    d = [ Date.new(2026, 1, 5), Date.new(2026, 1, 6), Date.new(2026, 1, 7) ]
    series = { series: d.zip([ 100.0, 105.0, 110.0 ]).map { |dt, v| { date: dt.to_s, value: v } } }
    fake = Object.new
    def fake.closes(*, **) = { "HPX" => { Date.new(2026, 1, 6) => 10.0, Date.new(2026, 1, 7) => 12.0 } }

    PortfolioPerformance.stub(:cached, series) do
      YahooFinance::HistoryCache.stub(:new, fake) do
        r = HoldingsPerformance.new(portfolio, from: d.first, to: d.last).call
        assert_equal [ 0.0, 5.0, 10.0 ], r[:portfolio]
        pos = r[:positions].sole
        assert_equal [ nil, 0.0, 20.0 ], pos[:values]
        assert_equal 20.0, pos[:return_pct]
      end
    end
  end
end
