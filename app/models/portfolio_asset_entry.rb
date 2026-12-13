class PortfolioAssetEntry < ApplicationRecord
  belongs_to :portfolio
  belongs_to :asset

  validates :shares, presence: true, numericality: { greater_than: 0 }
  validates :asset_id, uniqueness: { scope: :portfolio_id }

  def current_price
    asset.price_usd || purchase_price || 1.0
  end

  def current_value
    shares * current_price
  end

  def weight_in_portfolio
    total = portfolio.total_allocation
    total.zero? ? 0 : current_value / total
  end
end
