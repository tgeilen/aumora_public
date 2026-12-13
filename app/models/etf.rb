require 'activerecord-import'

class Etf < ApplicationRecord
  belongs_to :provider, class_name: 'EtfProvider'
  has_many :holdings, class_name: 'EtfHolding', dependent: :destroy
  has_many :assets, through: :holdings
  has_many :portfolio_entries, dependent: :destroy
  has_many :portfolios, through: :portfolio_entries
  
  validates :ticker, presence: true
  validates :name, presence: true
  validates :ticker, uniqueness: { scope: :provider_id }
  
  def formatted_metadata
    metadata || {}
  end

  # True when the stored price was written within the last 30 minutes.
  def live_price_fresh?
    price_usd_at.present? && price_usd_at >= 30.minutes.ago
  end
  
  # Collapse parsed rows that share an asset identifier (normalized ticker, or
  # the name when there is no usable ticker) into one row with summed weight.
  # The first row's details win (rows arrive largest-weight first), except that
  # any equity row makes the asset equity, matching Asset's "equity wins" rule.
  def self.aggregate_holdings_by_identifier(holdings_data)
    holdings_data.each_with_object({}) do |row, groups|
      identifier = Asset.normalize_identifier(row[:ticker].presence || row[:identifier]).presence ||
                   Asset.normalize_identifier(row[:name].to_s.parameterize).presence
      next unless identifier

      # Two stocks can share a ticker in one fund (ENR = Siemens Energy on Xetra
      # and Energizer on NYSE in an all-world ETF): equity rows are only summed
      # when their ISINs agree. Bond rows of one issuer still sum (many ISINs).
      key = row[:asset_class] == 'equity' && row[:isin].present? ? "#{identifier}|#{row[:isin]}" : identifier

      if (group = groups[key])
        group[:weight] += row[:weight].to_f
        group[:asset_class] = 'equity' if row[:asset_class] == 'equity'
      else
        groups[key] = row.merge(identifier: identifier, weight: row[:weight].to_f)
      end
    end.values
  end

  def hedged_share_class?
    name.to_s.match?(/hedged/i)
  end

  def update_holdings_from_data(holdings_data, as_of_date)
    # Use transaction to ensure atomicity
    transaction do
      # Clear existing holdings from the same date
      holdings.where(as_of_date: as_of_date).delete_all
      
      # Process holdings data
      # Debug: Log sample of holding data to check for price and currency
      Rails.logger.info("Saving holdings for ETF #{ticker} with as_of_date: #{as_of_date}")
      if holdings_data.any?
        sample_holdings = holdings_data.first(3)
        Rails.logger.info("Sample of holdings data:")
        sample_holdings.each do |h|
          has_price = h[:price].present?
          Rails.logger.info("  #{h[:ticker] || h[:name]}: price=#{h[:price].inspect}, currency=#{h[:currency].inspect}, has_price=#{has_price}")
        end
        
        # Count holdings with price data
        with_price = holdings_data.count { |h| h[:price].present? }
        Rails.logger.info("Holdings with price data: #{with_price}/#{holdings_data.size}")
      end
      
      # One holding per asset. Funds list one row per instrument, so an issuer
      # with several bonds (or a stock + bonds) appears many times under the
      # same ticker. Rows that resolve to the same asset are summed: the asset
      # carries the issuer's full exposure. (Previously repeats were renamed
      # "STLA_2", fuzzy-matched back to "STLA", and then silently dropped by the
      # holding uniqueness check, losing ~45% of a typical bond fund's weight.)
      holdings_by_asset = {}

      self.class.aggregate_holdings_by_identifier(holdings_data).each do |holding_data|
        asset_details = {
          asset_identifier: holding_data[:identifier],
          asset_name: holding_data[:name],
          asset_type: holding_data[:asset_class],
          industry: holding_data[:sector],
          country: holding_data[:country],
          isin: holding_data[:isin],
          # Currency-hedged share classes report constituent prices in the
          # fund's currency while labelling them with the market currency
          # (MSCI World EUR Hedged: GOOGL "271.34 USD" = the EUR price). Their
          # prices would overwrite the real ones, so they supply none.
          price: hedged_share_class? ? nil : holding_data[:price],
          currency: holding_data[:currency]
        }

        asset = Asset.find_or_create_by_normalized_identifier(asset_details)

        # Distinct identifiers can still resolve to one asset (Asset's base-id
        # matching), so merge again on the resolved asset.
        if (existing = holdings_by_asset[asset.id])
          existing.weight = existing.weight.to_f + holding_data[:weight].to_f
          next
        end

        new_holding = holdings.new(
          asset: asset,
          weight: holding_data[:weight],
          as_of_date: as_of_date
        )
        new_holding.metadata = holding_data[:metadata] if holding_data[:metadata].present?

        holdings_by_asset[asset.id] = new_holding
      end

      new_holdings = holdings_by_asset.values

      # Bulk insert all new holdings
      if new_holdings.any?
        import_result = EtfHolding.import new_holdings, validate: true, on_duplicate_key_ignore: true
        
        if import_result.failed_instances.any?
          # Log errors for failed instances
          import_result.failed_instances.each do |failed|
            Rails.logger.error("Failed to import holding: #{failed.errors.full_messages.join(', ')}")
          end
          
          # Only raise if all imports failed
          if import_result.failed_instances.length == new_holdings.length
            raise ActiveRecord::RecordInvalid, import_result.failed_instances.first
          end
        end
      end
      
      # Update the last_updated_at timestamp
      update!(last_updated_at: Time.current)
    end
  rescue ActiveRecord::Import::MissingColumnError => e
    Rails.logger.error("Bulk import error: #{e.message}")
    
    # Fall back to individual inserts if bulk import is not available
    self.class.aggregate_holdings_by_identifier(holdings_data).each do |holding_data|
      begin
        # Find or create the asset
        asset_details = {
          asset_identifier: holding_data[:identifier],
          asset_name: holding_data[:name],
          asset_type: holding_data[:asset_class],
          industry: holding_data[:sector],
          country: holding_data[:country]
        }
        
        asset = Asset.find_or_create_by_normalized_identifier(asset_details)
        
        # Create the holding with a link to the asset
        holding_attributes = {
          asset: asset,
          weight: holding_data[:weight],
          as_of_date: as_of_date
        }
        
        if holding_data[:metadata].present?
          holding_attributes[:metadata] = holding_data[:metadata]
        end
        
        holdings.create!(holding_attributes)
      rescue ActiveRecord::RecordInvalid => e
        Rails.logger.error("Failed to create holding: #{e.message}")
      end
    end
    
    # Update the last_updated_at timestamp
    update!(last_updated_at: Time.current)
  rescue => e
    Rails.logger.error("Unexpected error updating holdings: #{e.message}")
    Rails.logger.error(e.backtrace.join("\n"))
    raise
  end
end 