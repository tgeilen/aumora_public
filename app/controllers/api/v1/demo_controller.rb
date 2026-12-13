module Api
  module V1
    # The public, no-login demo (PublicDemo): hands out a session for the shared
    # read-only demo account, and lists the chat prompts it has answers for.
    class DemoController < BaseController
      skip_before_action :authenticate_user!, only: :create
      rate_limit to: 30, within: 1.hour, only: :create,
                 with: -> { render json: { error: "Too many demo sessions from this network — try again later." }, status: :too_many_requests }

      # POST /api/v1/demo_session
      def create
        user = PublicDemo.user
        portfolio = PublicDemo.portfolio(user)
        PublicDemo.ensure_recorded
        render json: {
          user: user.as_json(only: [ :id, :email, :demo_account ]),
          token: PublicDemo.token(user),
          portfolio_id: portfolio.id
        }, status: :ok
      end

      # GET /api/v1/demo/prompts — the example prompts with a recorded answer,
      # grouped for the chat's landing state.
      def prompts
        groups = DemoChatAnswer.ordered.pluck(:group_label, :prompt)
                               .group_by(&:first)
                               .map { |label, rows| { label: label, prompts: rows.map(&:last) } }
        render json: { groups: groups, currency: PublicDemo::CURRENCY }, status: :ok
      end
    end
  end
end
