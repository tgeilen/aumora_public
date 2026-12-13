# PortfolioCache — read-through cache for a portfolio's computed views
# (look-through breakdown/exposure, overlap, valuation, performance).
#
# Keys are built from what a view actually depends on, read off the already
# loaded entries, so nothing has to be invalidated by hand:
#   composition — positions, shares, cost basis, Yahoo tickers
#   holdings    — when each held ETF's constituents were last synced
#   prices      — the held ETFs'/assets' current prices
# A price refresh (every 15 min) therefore re-keys the price-dependent views,
# an ETF sync re-keys the look-through, and an edited position re-keys all.
#
# `bust!` bumps a per-portfolio generation: the manual "refresh from source"
# path, which recomputes everything on the next read. PortfolioCacheWarmJob
# fills the same keys in the background after price refreshes and syncs.
class PortfolioCache
  TTL = 1.day
  DEPENDENCIES = %i[composition holdings prices].freeze

  def initialize(portfolio)
    @portfolio = portfolio
  end

  def fetch(name, depends_on: DEPENDENCIES, params: nil, ttl: TTL, force: false, &block)
    Rails.cache.fetch(key(name, depends_on, params), expires_in: ttl, force: force, &block)
  end

  def self.bust!(portfolio_id)
    Rails.cache.write(generation_key(portfolio_id), SecureRandom.hex(4), expires_in: TTL * 7)
  end

  def self.generation_key(portfolio_id) = "pf:#{portfolio_id}:generation"

  # Changes on every bust!; other per-portfolio caches (risk) fold it in too.
  def generation
    @generation ||= Rails.cache.read(self.class.generation_key(portfolio.id)) || "0"
  end

  private

  attr_reader :portfolio

  def key(name, depends_on, params)
    parts = depends_on.map { |d| digest(send(:"#{d}_parts")) }
    parts << digest(params) if params.present?
    [ "pf", portfolio.id, name, generation, *parts ].join(":")
  end

  def etf_entries = portfolio.portfolio_entries.to_a
  def asset_entries = portfolio.portfolio_asset_entries.to_a

  def composition_parts
    etf_entries.map { |e| [ "e", e.id, e.etf_id, e.shares, e.purchase_price, e.purchase_date, e.etf.yahoo_ticker ] }.sort_by(&:to_s) +
      asset_entries.map { |e| [ "a", e.id, e.asset_id, e.shares, e.purchase_price, e.purchase_date, e.asset.yahoo_ticker ] }.sort_by(&:to_s)
  end

  def holdings_parts
    etf_entries.map { |e| [ e.etf_id, e.etf.last_updated_at&.to_i ] }.sort
  end

  def prices_parts
    etf_entries.map { |e| [ "e", e.etf_id, e.etf.price_usd, e.etf.price_usd_at&.to_i ] }.sort_by(&:to_s) +
      asset_entries.map { |e| [ "a", e.asset_id, e.asset.price_usd, e.asset.price_usd_at&.to_i ] }.sort_by(&:to_s)
  end

  def digest(value)
    Digest::SHA1.hexdigest(value.to_json)[0, 12]
  end
end
