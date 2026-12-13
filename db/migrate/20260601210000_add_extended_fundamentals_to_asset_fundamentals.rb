class AddExtendedFundamentalsToAssetFundamentals < ActiveRecord::Migration[8.0]
  def change
    add_column :asset_fundamentals, :forward_pe,      :float
    add_column :asset_fundamentals, :peg_ratio,       :float
    add_column :asset_fundamentals, :ev_to_ebitda,    :float
    add_column :asset_fundamentals, :return_on_equity, :float
    add_column :asset_fundamentals, :profit_margin,   :float
    add_column :asset_fundamentals, :debt_to_equity,  :float
  end
end
