class AddStatusToAssetFundamentals < ActiveRecord::Migration[8.0]
  def change
    add_column :asset_fundamentals, :status, :string, null: false, default: "ok"
    add_index  :asset_fundamentals, [ :ticker, :source, :status ]
  end
end
