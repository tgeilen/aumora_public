module Api
  module V1
    # Position edits proposed by the chat agent, confirmed by the owner in the app.
    # create only plans and stores (no portfolio writes); apply/reject resolve it.
    class PortfolioChangeProposalsController < BaseController
      include AiChat
      before_action :set_portfolio
      before_action :set_proposal, only: [ :show, :apply, :reject ]

      # POST { changes: [...], currency } -> proposed (201) | needs_clarification (200)
      def create
        changes = params.permit(changes: [
          :action, :kind, :ref, :shares, :value, :fraction, :all, :to_shares, :to_value, :price, :purchase_date
        ]).fetch(:changes, [])
        return render json: { error: "changes array is required" }, status: :bad_request if changes.blank?

        _currency, rate = display_currency_and_rate
        plan = PortfolioChangePlanner.new(@portfolio, changes, rate: rate).call
        unless plan.ok?
          return render json: { status: "needs_clarification", issues: plan.issues,
                                note: plan.issues.empty? ? "these changes leave the portfolio as it is" : nil }.compact
        end

        proposal = @portfolio.change_proposals.create!(requested: changes.map(&:to_h), operations: plan.operations)
        render json: { status: "proposed", proposal: proposal }, status: :created
      end

      def show
        render json: @proposal
      end

      def apply
        @proposal.apply!
        render json: @proposal
      rescue PortfolioChangeProposal::Stale
        render json: @proposal.as_json.merge(error: "The portfolio changed since this was proposed. Ask again for an updated proposal."),
               status: :conflict
      rescue ArgumentError, ActiveRecord::RecordInvalid => e
        render json: @proposal.reload.as_json.merge(error: e.message), status: :unprocessable_entity
      end

      def reject
        @proposal.reject!
        render json: @proposal
      rescue ArgumentError => e
        render json: @proposal.as_json.merge(error: e.message), status: :unprocessable_entity
      end

      private

      def set_portfolio
        @portfolio = current_user.portfolios.find(params[:portfolio_id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Portfolio not found" }, status: :not_found
      end

      def set_proposal
        @proposal = @portfolio.change_proposals.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Proposal not found" }, status: :not_found
      end
    end
  end
end
