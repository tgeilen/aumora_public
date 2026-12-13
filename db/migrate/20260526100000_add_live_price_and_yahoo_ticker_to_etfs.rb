class AddLivePriceAndYahooTickerToEtfs < ActiveRecord::Migration[8.0]
  def change
    add_column :etfs, :yahoo_ticker, :string
    add_column :etfs, :live_price, :decimal, precision: 15, scale: 6
    add_column :etfs, :live_price_at, :datetime
  end
end
