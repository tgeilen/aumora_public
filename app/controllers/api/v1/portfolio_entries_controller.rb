module Api
  module V1
    class PortfolioEntriesController < BaseController
      before_action :authenticate_user!
      before_action :set_portfolio
      after_action :warm_portfolio_caches, only: [ :create, :update, :destroy ]
      before_action :set_entry, only: [ :show, :update, :destroy ]

      def index
        entries = @portfolio.portfolio_entries.includes(:etf)
        render json: entries, include: :etf, status: :ok
      end

      def show
        render json: @entry, include: :etf, status: :ok
      end

      def create
        entry = @portfolio.portfolio_entries.build(entry_params)
        convert_purchase_price_to_usd(entry)

        if entry.save
          @created_etf = entry.etf
          render json: entry, include: :etf, status: :created
        else
          render json: { errors: entry.errors.full_messages }, status: :unprocessable_entity
        end
      end

      def update
        @entry.assign_attributes(entry_params)
        convert_purchase_price_to_usd(@entry) if @entry.purchase_price_changed?
        if @entry.save
          render json: @entry, include: :etf, status: :ok
        else
          render json: { errors: @entry.errors.full_messages }, status: :unprocessable_entity
        end
      end

      def destroy
        @entry.destroy
        head :no_content
      end

      private

      # Views are keyed on the composition, so they re-key by themselves; warm
      # them (and quote a newly added instrument live) in the background.
      def warm_portfolio_caches
        return unless response.successful? && @portfolio
        record = @created_etf
        LivePrice.ensure!(record) if record
        PortfolioCacheWarmJob.perform_later(@portfolio.id)
      end

      def set_portfolio
        @portfolio = current_user.portfolios.find(params[:portfolio_id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Portfolio not found" }, status: :not_found
      end

      def set_entry
        @entry = @portfolio.portfolio_entries.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Entry not found" }, status: :not_found
      end

      def entry_params
        params.require(:entry).permit(:etf_id, :shares, :purchase_price, :purchase_date)
      end

      def convert_purchase_price_to_usd(entry)
        return unless entry.purchase_price.present?
        currency = params.dig(:entry, :purchase_currency).to_s.upcase
        return if currency.blank? || currency == "USD"

        usd = ExchangeRate.convert_to_usd(entry.purchase_price, currency)
        entry.purchase_price = usd if usd
      end
    end
  end
end
