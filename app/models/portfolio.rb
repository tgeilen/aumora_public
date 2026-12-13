class Portfolio < ApplicationRecord
  belongs_to :user
  has_many :portfolio_entries, dependent: :destroy

  before_destroy :nullify_active_portfolio_reference
  after_create   :auto_set_active_portfolio
  after_destroy  :auto_set_active_portfolio
  has_many :etfs, through: :portfolio_entries
  has_many :portfolio_asset_entries, dependent: :destroy
  has_many :assets, through: :portfolio_asset_entries
  has_many :conversations, dependent: :destroy
  has_many :change_proposals, class_name: "PortfolioChangeProposal", dependent: :destroy

  # Alias portfolio_entries as entries for frontend consistency
  alias_method :entries, :portfolio_entries
  alias_method :asset_entries, :portfolio_asset_entries
  
  validates :name, presence: true
  validates :name, uniqueness: { scope: :user_id }
  
  def total_allocation
    etf_allocation = portfolio_entries.sum(&:current_value)
    asset_allocation = portfolio_asset_entries.sum(&:current_value)
    etf_allocation + asset_allocation
  end
  
  # Biggest look-through holdings per sector and country (expandable rows).
  def category_members(limit: 25)
    look_through_engine.category_members(limit: limit)
  end

  def holdings_breakdown
    # Combined sector/country breakdown via the shared look-through engine.
    look_through_engine.breakdown
  end
  
  # ETF-specific holdings breakdown
  def etf_holdings_breakdown
    result = { stocks: {}, industries: {}, countries: {} }
    process_etf_holdings_normalized(result)
    result
  end
  
  # Asset-specific holdings breakdown
  def asset_holdings_breakdown
    result = { stocks: {}, industries: {}, countries: {} }
    process_direct_asset_holdings_normalized(result)
    result
  end
  
  # Calculate total exposure to individual securities (direct + via ETFs).
  def total_holdings_exposure
    look_through_engine.exposure
  end

  def look_through_flow(top: 5)
    look_through_engine.flow(top: top)
  end
  
  def etf_overlap
    etf_list = portfolio_entries.map { |e| { id: e.etf_id, ticker: e.etf.ticker, name: e.etf.name } }
    empty = { overlapping: [], etf_count: portfolio_entries.size, etfs: etf_list, similarity_matrix: [] }
    return empty if portfolio_entries.size < 2

    total_etf_value = portfolio_entries.sum(&:current_value).to_f
    return empty if total_etf_value.zero?

    etf_ids = portfolio_entries.map(&:etf_id)

    etf_dates = EtfHolding.where(etf_id: etf_ids)
                           .group(:etf_id)
                           .select('etf_id, MAX(as_of_date) as max_date')
                           .each_with_object({}) { |r, h| h[r.etf_id] = r.max_date }

    all_holdings = EtfHolding.includes(:asset, :etf)
                              .where(etf_id: etf_ids)
                              .where(as_of_date: etf_dates.values.uniq)
    holdings_by_etf = all_holdings.group_by(&:etf_id)

    asset_map      = {}
    weight_vectors = {}
    holdings_detail = {}

    portfolio_entries.each do |entry|
      etf = entry.etf
      etf_portfolio_weight = entry.current_value.to_f / total_etf_value
      latest_date = etf_dates[entry.etf_id]
      next unless latest_date

      holdings = holdings_by_etf[entry.etf_id]&.select { |h| h.as_of_date == latest_date } || []
      weight_vectors[entry.etf_id] = {}
      holdings_detail[entry.etf_id] = holdings
        .sort_by { |h| -h.weight.to_f }
        .first(100)
        .map { |h| { identifier: h.asset.identifier, name: h.asset.name, weight: h.weight.to_f } }

      holdings.each do |holding|
        key = holding.asset.identifier
        weight_vectors[entry.etf_id][key] = holding.weight.to_f

        asset_map[key] ||= {
          identifier: key,
          name: holding.asset.name,
          industry: holding.asset.industry,
          country: holding.asset.country,
          combined_weight: 0.0,
          etfs: []
        }

        asset_map[key][:combined_weight] += holding.weight.to_f * etf_portfolio_weight
        asset_map[key][:etfs] << {
          etf_id: etf.id,
          ticker: etf.ticker,
          name: etf.name,
          weight_in_etf: holding.weight.to_f,
          etf_portfolio_weight: etf_portfolio_weight
        }
      end
    end

    overlapping = asset_map.values
                            .select { |a| a[:etfs].size >= 2 }
                            .sort_by { |a| -a[:combined_weight] }

    # Pairwise portfolio overlap coefficient: Σ min(wA_i, wB_i) for all shared assets i
    n = etf_list.size
    matrix = Array.new(n) { Array.new(n, 0.0) }
    n.times do |i|
      matrix[i][i] = 1.0
      (i + 1...n).each do |j|
        wi = weight_vectors[etf_list[i][:id]] || {}
        wj = weight_vectors[etf_list[j][:id]] || {}
        overlap = (wi.keys & wj.keys).sum { |k| [wi[k], wj[k]].min }.round(4)
        matrix[i][j] = overlap
        matrix[j][i] = overlap
      end
    end

    { overlapping: overlapping, etf_count: portfolio_entries.size, etfs: etf_list, similarity_matrix: matrix, holdings_by_etf: holdings_detail, total_etf_value: total_etf_value }
  end

  # Time of the last successful ETF holdings fetch. (Asset#updated_at doesn't
  # work here: syncs refresh existing assets via update_columns, which skips it.)
  def last_etf_sync_at
    Etf.maximum(:last_updated_at)
  end
  
  private

  # Real associations fed to the shared engine (scenarios feed it a virtual set).
  def look_through_engine
    LookThroughEngine.new(etf_positions: portfolio_entries.to_a,
                          asset_positions: portfolio_asset_entries.to_a)
  end

  def nullify_active_portfolio_reference
    user.update_column(:active_portfolio_id, nil) if user.active_portfolio_id == id
  end

  def auto_set_active_portfolio
    user.reload
    return if user.active_portfolio_id.present?
    remaining = user.portfolios.to_a
    user.update_column(:active_portfolio_id, remaining.first.id) if remaining.count == 1
  end

  def total_shares
    portfolio_entries.sum(:shares)
  end
  
  # Process ETF holdings with percentages normalized to only the ETF portion
  def process_etf_holdings_normalized(result)
    # Return early if no ETFs
    return if portfolio_entries.empty?
    
    # Calculate total ETF value
    total_etf_value = portfolio_entries.sum(&:current_value)
    
    # Return early if no value
    return if total_etf_value.zero?
    
    # Collect all ETFs first
    etfs = portfolio_entries.map(&:etf)
    
    # Get latest dates for each ETF to avoid multiple DB calls
    etf_dates = {}
    EtfHolding.where(etf_id: etfs.map(&:id)).group(:etf_id).select('etf_id, MAX(as_of_date) as max_date').each do |record|
      etf_dates[record.etf_id] = record.max_date
    end
    
    # Preload all holdings with their assets in a single query
    all_holdings = EtfHolding.includes(:asset)
                    .where(etf_id: etfs.map(&:id))
                    .where(as_of_date: etf_dates.values.uniq)
    
    # Group holdings by ETF for efficient processing
    holdings_by_etf = all_holdings.group_by(&:etf_id)
    
    portfolio_entries.each do |entry|
      etf = entry.etf
      
      # Calculate this ETF's proportion based on its current value
      etf_proportion = entry.current_value / total_etf_value
      
      # Get the latest holdings for this ETF (already preloaded)
      latest_date = etf_dates[etf.id]
      next unless latest_date
      
      etf_holdings = holdings_by_etf[etf.id]&.select { |h| h.as_of_date == latest_date } || []
      next if etf_holdings.empty?
      
      # Apply this proportion to each holding
      etf_holdings.each do |holding|
        weighted_percent = holding.weight * etf_proportion
        
        # Add to stocks breakdown
        asset_key = "#{holding.asset.identifier}:#{holding.asset.name}"
        result[:stocks][asset_key] ||= 0
        result[:stocks][asset_key] += weighted_percent
        
        # Add to industry breakdown
        if holding.industry.present?
          result[:industries][holding.industry] ||= 0
          result[:industries][holding.industry] += weighted_percent
        end
        
        # Add to country breakdown
        if holding.country.present?
          result[:countries][holding.country] ||= 0
          result[:countries][holding.country] += weighted_percent
        end
      end
    end
  end
  
  # Process direct asset holdings with percentages normalized to only the asset portion
  def process_direct_asset_holdings_normalized(result)
    # Calculate total direct asset value
    total_asset_value = portfolio_asset_entries.sum { |entry| entry.current_value }
    
    # Return early if no assets or total value is zero
    return if total_asset_value.zero?
    
    portfolio_asset_entries.each do |entry|
      asset = entry.asset
      entry_value = entry.current_value
      
      # Calculate weight as percentage of only the direct asset value
      weight_percent = entry_value / total_asset_value
      
      # Add to stocks breakdown
      asset_key = "#{asset.identifier}:#{asset.name}"
      result[:stocks][asset_key] ||= 0
      result[:stocks][asset_key] += weight_percent
      
      # Add to industry breakdown
      if asset.industry.present?
        result[:industries][asset.industry] ||= 0
        result[:industries][asset.industry] += weight_percent
      end
      
      # Add to country breakdown
      if asset.country.present?
        result[:countries][asset.country] ||= 0
        result[:countries][asset.country] += weight_percent
      end
    end
  end
end 