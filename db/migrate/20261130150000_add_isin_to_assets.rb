# Holdings carry an ISIN per row (iShares API). Storing it on the asset lets the
# sync tell apart different securities that share a ticker across exchanges
# (Siemens Energy "ENR" on Xetra vs Energizer "ENR" on NYSE were one asset).
class AddIsinToAssets < ActiveRecord::Migration[8.0]
  def change
    add_column :assets, :isin, :string
    add_index :assets, :isin
  end
end
