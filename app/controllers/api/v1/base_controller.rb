module Api
  module V1
    class BaseController < ApplicationController
      # Disable CSRF protection for API requests
      skip_before_action :verify_authenticity_token

      # Add authentication for API controllers
      before_action :authenticate_user!

      # The public demo account (PublicDemo) is shared by anonymous visitors:
      # it may read everything it owns but change nothing, and is rate-limited
      # per IP so the demo can't be used to hammer the market-data sources.
      before_action :enforce_demo_read_only
      rate_limit to: 180, within: 1.minute, if: :demo_account?,
                 with: -> { render json: { error: "Too many requests — slow down a little.", demo: true }, status: :too_many_requests }

      # Non-GET actions the demo account may use: pure computations that save
      # nothing, the (replayed) chat, and signing out. "controller#action".
      DEMO_ALLOWED_WRITES = %w[
        portfolios#scenario portfolios#shock portfolios#projection
        chat_stream#create sessions#destroy base#options
      ].freeze

      # GETs the demo may not use: ISIN lookup creates ETFs/assets and calls OpenFIGI.
      DEMO_BLOCKED_READS = %w[isin_lookup#show].freeze

      # Actions that can fetch from Yahoo/SEC for any ticker a visitor names (or,
      # for the chat, hold a server thread while replaying). Anonymous visitors
      # get a tighter budget per IP, and all of them share an hourly cap, so the
      # demo can't be used to get the server's IP banned by a data source.
      DEMO_COSTLY_ACTIONS = %w[
        portfolios#instrument_performance portfolios#instrument_fundamentals
        portfolios#instrument_financials portfolios#instrument_comparison
        portfolios#instrument_insights portfolios#instrument_analysis
        portfolios#etf_top_holdings portfolios#scenario portfolios#shock
        portfolios#projection etfs#show assets#show chat_stream#create
      ].freeze
      rate_limit to: 30, within: 1.minute, name: "demo-costly-ip", if: :demo_costly_action?,
                 with: -> { render json: { error: "Too many requests — slow down a little.", demo: true }, status: :too_many_requests }
      rate_limit to: 1500, within: 1.hour, name: "demo-costly-all", by: -> { "all" }, if: :demo_costly_action?,
                 with: -> { render json: { error: "The demo is busy right now — try again in a while.", demo: true }, status: :too_many_requests }

      # Handle CORS preflight OPTIONS requests
      def options
        head :ok
      end

      protected

      # Use Devise JWT authentication
      # Let Devise handle the JWT token authentication
      # The authenticate_user! method is provided by Devise

      def current_user
        @current_user ||= warden.authenticate(:scope => :user)
      end

      def demo_account?
        !!current_user&.demo_account?
      end

      def demo_costly_action?
        demo_account? && DEMO_COSTLY_ACTIONS.include?("#{controller_name}##{action_name}")
      end

      def enforce_demo_read_only
        return unless demo_account?
        return render_demo_unavailable if DEMO_BLOCKED_READS.include?("#{controller_name}##{action_name}")
        return if request.get? || request.head?
        return if DEMO_ALLOWED_WRITES.include?("#{controller_name}##{action_name}")

        render_demo_unavailable
      end

      def render_demo_unavailable
        render json: { error: "Not available in the demo — create a free account to use this.", demo: true },
               status: :forbidden
      end
    end
  end
end
