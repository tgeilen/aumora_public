class AddLivePriceAndYahooTickerToAssets < ActiveRecord::Migration[8.0]
  def change
    add_column :assets, :yahoo_ticker, :string
    add_column :assets, :live_price_usd, :decimal, precision: 15, scale: 6
    add_column :assets, :live_price_usd_at, :datetime
  end
end
