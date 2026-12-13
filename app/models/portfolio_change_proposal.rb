# A set of position edits the chat agent proposed for a portfolio. Nothing is
# written to the portfolio until the owner accepts it in the app
# (PortfolioChangeProposal#apply!). `operations` are the resolved, concrete
# edits (see PortfolioChangePlanner); `requested` keeps what the agent asked for.
class PortfolioChangeProposal < ApplicationRecord
  STATUSES = %w[pending applied rejected stale].freeze

  belongs_to :portfolio

  validates :status, inclusion: { in: STATUSES }

  class Stale < StandardError; end

  def pending? = status == "pending"

  # Applies every operation in one transaction. Raises Stale (and marks the
  # proposal stale) if a position changed since the proposal was made, so a
  # confirmed edit never lands on numbers the owner did not see.
  def apply!
    raise ArgumentError, "proposal is #{status}" unless pending?

    transaction do
      operations.each { |op| apply_operation(op.with_indifferent_access) }
      update!(status: "applied", resolved_at: Time.current)
    end
    PortfolioCacheWarmJob.perform_later(portfolio_id)
    self
  rescue Stale
    update!(status: "stale", resolved_at: Time.current)
    raise
  end

  def reject!
    raise ArgumentError, "proposal is #{status}" unless pending?

    update!(status: "rejected", resolved_at: Time.current)
  end

  def as_json(*)
    { id: id, portfolio_id: portfolio_id, status: status, resolved_at: resolved_at,
      created_at: created_at, operations: operations }
  end

  private

  def apply_operation(op)
    scope = op[:kind] == "etf" ? portfolio.portfolio_entries : portfolio.portfolio_asset_entries
    fk = op[:kind] == "etf" ? :etf_id : :asset_id
    entry = scope.lock.find_by(fk => op[:instrument_id])
    before = op[:shares_before].to_f

    raise Stale if entry.nil? ? before.positive? : (entry.shares.to_f - before).abs > 1e-6

    case op[:op]
    when "delete"
      entry&.destroy!
    when "create", "update"
      attrs = { shares: op[:shares_after], purchase_price: op[:purchase_price_after],
                purchase_date: op[:purchase_date_after] }
      entry ? entry.update!(attrs) : scope.create!(attrs.merge(fk => op[:instrument_id]))
    end
  end
end
