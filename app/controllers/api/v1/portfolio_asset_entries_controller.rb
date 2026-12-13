module Api
  module V1
    class PortfolioAssetEntriesController < BaseController
      before_action :set_portfolio
      after_action :warm_portfolio_caches, only: [:create, :update, :destroy]
      before_action :set_portfolio_asset_entry, only: [:show, :update, :destroy]
      
      def index
        @portfolio_asset_entries = @portfolio.portfolio_asset_entries.includes(:asset)
        
        render json: @portfolio_asset_entries.map { |entry| 
          entry_json(entry)
        }
      end
      
      def show
        render json: entry_json(@portfolio_asset_entry)
      end
      
      def create
        @portfolio_asset_entry = @portfolio.portfolio_asset_entries.new(portfolio_asset_entry_params)
        convert_purchase_price_to_usd(@portfolio_asset_entry)

        if @portfolio_asset_entry.save
          @created_asset = @portfolio_asset_entry.asset
          render json: entry_json(@portfolio_asset_entry), status: :created
        else
          render json: { errors: @portfolio_asset_entry.errors }, status: :unprocessable_entity
        end
      end
      
      def update
        @portfolio_asset_entry.assign_attributes(portfolio_asset_entry_params)
        convert_purchase_price_to_usd(@portfolio_asset_entry) if @portfolio_asset_entry.purchase_price_changed?
        if @portfolio_asset_entry.save
          render json: entry_json(@portfolio_asset_entry)
        else
          render json: { errors: @portfolio_asset_entry.errors }, status: :unprocessable_entity
        end
      end
      
      def destroy
        @portfolio_asset_entry.destroy
        head :no_content
      end
      
      private

      # Views are keyed on the composition, so they re-key by themselves; warm
      # them (and quote a newly added instrument live) in the background.
      def warm_portfolio_caches
        return unless response.successful? && @portfolio
        record = @created_asset
        LivePrice.ensure!(record) if record
        PortfolioCacheWarmJob.perform_later(@portfolio.id)
      end
      
      def set_portfolio
        @portfolio = current_user.portfolios.find(params[:portfolio_id])
      end
      
      def set_portfolio_asset_entry
        @portfolio_asset_entry = @portfolio.portfolio_asset_entries.find(params[:id])
      end
      
      def portfolio_asset_entry_params
        params.require(:portfolio_asset_entry).permit(:asset_id, :shares, :purchase_price, :purchase_date)
      end

      def convert_purchase_price_to_usd(entry)
        return unless entry.purchase_price.present?
        currency = params.dig(:portfolio_asset_entry, :purchase_currency).to_s.upcase
        return if currency.blank? || currency == 'USD'

        usd = ExchangeRate.convert_to_usd(entry.purchase_price, currency)
        entry.purchase_price = usd if usd
      end
      
      def entry_json(entry)
        {
          id: entry.id,
          asset_id: entry.asset_id,
          asset_identifier: entry.asset.identifier,
          asset_name: entry.asset.name,
          asset_type: entry.asset.asset_type,
          shares: entry.shares,
          purchase_price: entry.purchase_price,
          purchase_date: entry.purchase_date,
          current_price: entry.current_price,
          current_value: entry.current_value,
          weight_in_portfolio: entry.weight_in_portfolio,
          created_at: entry.created_at,
          updated_at: entry.updated_at
        }
      end
    end
  end
end 