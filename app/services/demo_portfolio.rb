# DemoPortfolio — a realistic sample portfolio (~€85k: a world core, tech and
# Nasdaq satellites, a near-duplicate ACWI fund, a few US mega-caps) for showing
# Aumora without the owner's real numbers. One per user, flagged `demo`, built
# from instruments with reliable Yahoo prices. Idempotent: returns the existing
# demo portfolio if there is one.
class DemoPortfolio
  NAME = "Demo portfolio".freeze
  # [kind, ref, target value in USD, cost basis as a share of today's price]
  POSITIONS = [
    [ :etf, "EUNL", 42_000, 0.78 ],
    [ :etf, "IUSQ", 6_000, 0.85 ],
    [ :etf, "QDVE", 9_500, 0.72 ],
    [ :etf, "EXXT", 8_000, 0.80 ],
    [ :asset, "AAPL", 7_000, 0.70 ],
    [ :asset, "MSFT", 5_500, 0.88 ],
    [ :asset, "NVDA", 6_000, 0.45 ],
    [ :asset, "AMZN", 4_000, 0.82 ]
  ].freeze

  def initialize(user)
    @user = user
  end

  def call
    existing = @user.portfolios.find_by(demo: true)
    return existing if existing

    portfolio = @user.portfolios.create!(name: unique_name, demo: true)
    POSITIONS.each { |kind, ref, value, cost| add(portfolio, kind, ref, value, cost) }
    PortfolioCacheWarmJob.perform_later(portfolio.id)
    portfolio
  end

  private

  def add(portfolio, kind, ref, value, cost)
    record = kind == :etf ? Etf.find_by(ticker: ref) : Asset.find_by(identifier: ref)
    return unless record

    record = LivePrice.ensure!(record)
    price = record.price_usd.to_f
    return unless price.positive?

    shares = (value / price).round(kind == :etf ? 0 : 1)
    return unless shares.positive?

    attrs = { shares: shares, purchase_price: (price * cost).round(2), purchase_date: nil }
    kind == :etf ? portfolio.portfolio_entries.create!(attrs.merge(etf: record)) : portfolio.portfolio_asset_entries.create!(attrs.merge(asset: record))
  end

  def unique_name
    @user.portfolios.exists?(name: NAME) ? "#{NAME} #{SecureRandom.hex(2)}" : NAME
  end
end
