require "test_helper"

class PortfolioChangePlannerTest < ActiveSupport::TestCase
  setup do
    provider = EtfProvider.create!(name: "iShares Plan")
    @etf = Etf.create!(ticker: "IWDA", name: "iShares Core MSCI World", provider: provider,
                       yahoo_ticker: "IWDA.AS", price_usd: 100, price_usd_at: Time.current)
    @apple = Asset.create!(identifier: "AAPL", name: "Apple Inc", asset_type: "equity", price_usd: 200, price_usd_at: Time.current, isin: "US0378331005")
    @msft = Asset.create!(identifier: "MSFT", name: "Microsoft Corp", asset_type: "equity", price_usd: 400, price_usd_at: Time.current)
    user = User.create!(email: "plan@test.com", password: "password123",
                        password_confirmation: "password123", confirmed_at: Time.current)
    @portfolio = user.portfolios.create!(name: "Plan PF")
    @portfolio.portfolio_entries.create!(etf: @etf, shares: 10, purchase_price: 80, purchase_date: Date.new(2024, 1, 2))
    @portfolio.portfolio_asset_entries.create!(asset: @apple, shares: 5, purchase_price: 150)
  end

  def plan(*changes, rate: 1.0) = PortfolioChangePlanner.new(@portfolio, changes, rate: rate).call

  test "buy into a held position averages the cost basis" do
    result = plan({ action: "buy", ref: "aapl", shares: 5 })
    assert result.ok?
    op = result.operations.sole
    assert_equal "update", op[:op]
    assert_equal 10.0, op[:shares_after]
    assert_in_delta 175.0, op[:purchase_price_after] # (5*150 + 5*200) / 10
    assert_nil op[:purchase_date_after] # an undated position stays undated
  end

  test "buying more keeps the position's first purchase date" do
    op = plan({ action: "buy", ref: "IWDA", shares: 1, purchase_date: Date.current.to_s }).operations.sole
    assert_equal "2024-01-02", op[:purchase_date_after]
  end

  test "buy of a new instrument by value in display currency" do
    op = plan({ action: "buy", ref: "Microsoft", value: 800, price: 360 }, rate: 0.9).operations.sole
    assert_equal "create", op[:op]
    assert_in_delta 2.2222, op[:shares_after], 1e-3  # 800 EUR / 360 EUR
    assert_in_delta 400.0, op[:purchase_price_after]   # 360 EUR -> 400 USD
    assert_equal Date.current.to_s, op[:purchase_date_after]
  end

  test "sell all and remove produce a delete; refs match yahoo tickers and ISINs" do
    ops = plan({ action: "sell", ref: "IWDA.AS", all: true }, { action: "remove", ref: "US0378331005" }).operations
    assert_equal %w[delete delete], ops.map { |o| o[:op] }
  end

  test "changes to one instrument fold into one operation" do
    op = plan({ action: "sell", ref: "IWDA", fraction: 0.5 }, { action: "edit", ref: "IWDA", purchase_date: "2023-05-01" })
         .operations.sole
    assert_equal 5.0, op[:shares_after]
    assert_equal "2023-05-01", op[:purchase_date_after]
  end

  test "unknown, ambiguous, and not-held refs come back as issues" do
    Asset.create!(identifier: "AAPL.X", name: "Apple Hospitality", asset_type: "equity")
    result = plan({ action: "sell", ref: "MSFT", all: true }, { action: "buy", ref: "Nonexistent Co", shares: 1 },
                  { action: "buy", ref: "Apple H", shares: 1 }, { action: "sell", ref: "AAPL", shares: 99 })
    refute result.ok?
    assert_equal %w[not_held unknown invalid], result.issues.map { |i| i[:status].to_s }.values_at(0, 1, 2)
  end

  test "ambiguous universe match lists candidates" do
    Asset.create!(identifier: "MSFX", name: "Microsoft Japan", asset_type: "equity")
    issue = plan({ action: "buy", ref: "Microsoft", shares: 1 }).issues.sole
    assert_equal :ambiguous, issue[:status]
    assert_equal 2, issue[:candidates].size
  end
end

class PortfolioChangeProposalTest < ActiveSupport::TestCase
  setup do
    @asset = Asset.create!(identifier: "NVDA", name: "Nvidia", asset_type: "equity", price_usd: 100, price_usd_at: Time.current)
    user = User.create!(email: "prop@test.com", password: "password123",
                        password_confirmation: "password123", confirmed_at: Time.current)
    @portfolio = user.portfolios.create!(name: "Prop PF")
    @entry = @portfolio.portfolio_asset_entries.create!(asset: @asset, shares: 3, purchase_price: 90)
  end

  def propose(*changes)
    ops = PortfolioChangePlanner.new(@portfolio, changes).call.operations
    @portfolio.change_proposals.create!(requested: changes, operations: ops)
  end

  test "apply writes the operations once" do
    proposal = propose({ action: "buy", ref: "NVDA", shares: 1 })
    proposal.apply!
    assert_equal "applied", proposal.reload.status
    assert_equal 4, @entry.reload.shares
    assert_raises(ArgumentError) { proposal.apply! }
  end

  test "apply refuses when the position changed since the proposal" do
    proposal = propose({ action: "remove", ref: "NVDA" })
    @entry.update!(shares: 7)
    assert_raises(PortfolioChangeProposal::Stale) { proposal.apply! }
    assert_equal "stale", proposal.reload.status
    assert_equal 7, @entry.reload.shares
  end

  test "reject leaves the portfolio untouched" do
    proposal = propose({ action: "remove", ref: "NVDA" })
    proposal.reject!
    assert_equal "rejected", proposal.reload.status
    assert @entry.reload.persisted?
  end
end

class PriceSourceTest < ActiveSupport::TestCase
  setup do
    @provider = EtfProvider.create!(name: "iShares Px")
  end

  def sync(etf_name, price)
    etf = Etf.create!(ticker: "T#{SecureRandom.hex(2)}", name: etf_name, provider: @provider)
    etf.update_holdings_from_data([ { ticker: "PXCO", name: "Px Co", asset_class: "equity", weight: 1.0,
                                      price: price, currency: "USD" } ], Date.current)
    Asset.find_by(identifier: "PXCO")
  end

  test "hedged share classes supply no constituent prices" do
    assert_nil sync("iShares MSCI World EUR Hedged UCITS ETF (Acc)", 271.34).price_usd
    assert_equal 295.16, sync("iShares Core S&P 500 UCITS ETF", 295.16).price_usd.to_f
  end

  test "a holdings sync does not overwrite a recent live quote" do
    asset = Asset.create!(identifier: "PXCO", name: "Px Co", asset_type: "equity", price_usd: 300, price_usd_at: 1.hour.ago)
    sync("iShares Core S&P 500 UCITS ETF", 280)
    assert_equal 300, asset.reload.price_usd.to_f

    asset.update!(price_usd_at: 2.days.ago)
    sync("iShares Core MSCI World UCITS ETF", 280)
    assert_equal 280, asset.reload.price_usd.to_f
  end
end

class LivePriceTest < ActiveSupport::TestCase
  setup { LivePrice.enabled = true }
  teardown { LivePrice.enabled = false }

  test "re-quotes a stale instrument and leaves a fresh one alone" do
    stale = Asset.create!(identifier: "LPST", name: "Stale", price_usd: 274.96, price_usd_at: 1.day.ago)
    fresh = Asset.create!(identifier: "LPFR", name: "Fresh", price_usd: 10, price_usd_at: 1.minute.ago)
    calls = []
    quote = ->(type, id) { calls << id; Asset.where(id: id).update_all(price_usd: 299.98, price_usd_at: Time.current) }
    SinglePriceRefreshJob.stub(:perform_now, quote) do
      assert_equal 299.98, LivePrice.ensure!(stale).price_usd.to_f
      assert_equal 10, LivePrice.ensure!(fresh).price_usd.to_f
    end
    assert_equal [ stale.id ], calls
  end
end
