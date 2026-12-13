class CreateAssetFundamentals < ActiveRecord::Migration[8.0]
  def change
    create_table :asset_fundamentals do |t|
      t.string :ticker, null: false
      t.string :source, null: false, default: "yahoo_finance"
      t.float :trailing_pe
      t.float :price_to_book
      t.float :dividend_yield
      t.float :market_cap
      t.datetime :fetched_at, null: false

      t.timestamps
    end

    add_index :asset_fundamentals, [ :ticker, :source ], unique: true
    add_index :asset_fundamentals, :ticker
  end
end
