class PortfolioEntry < ApplicationRecord
  belongs_to :portfolio
  belongs_to :etf

  validates :shares, presence: true, numericality: { greater_than: 0 }
  validates :etf_id, uniqueness: { scope: :portfolio_id }

  def current_price
    etf.price_usd || purchase_price || 1.0
  end

  def current_value
    shares * current_price
  end

  def weight_in_portfolio
    total = portfolio.total_allocation
    total.zero? ? 0 : current_value / total
  end
end
