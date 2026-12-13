class CreateEtfPriceHistories < ActiveRecord::Migration[8.0]
  def change
    create_table :etf_price_histories do |t|
      t.references :etf, null: false, foreign_key: true
      t.date :date, null: false
      t.decimal :nav, precision: 16, scale: 6, null: false
      t.string :currency, limit: 3
      t.timestamps
    end
    add_index :etf_price_histories, [ :etf_id, :date ], unique: true
  end
end
