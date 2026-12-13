# Peer-group fields for the Compare tab's industry percentiles: Yahoo's
# sector/industry taxonomy (the per-asset `industry` from ETF providers is coarse
# and mixes languages) plus two metrics the percentile table ranks.
class AddPeerFieldsToAssetFundamentals < ActiveRecord::Migration[8.0]
  def change
    add_column :asset_fundamentals, :sector, :string
    add_column :asset_fundamentals, :industry, :string
    add_column :asset_fundamentals, :revenue_growth, :float
    add_column :asset_fundamentals, :operating_margin, :float
    add_index :asset_fundamentals, :sector
  end
end
