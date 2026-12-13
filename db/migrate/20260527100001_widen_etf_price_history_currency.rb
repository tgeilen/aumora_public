class WidenEtfPriceHistoryCurrency < ActiveRecord::Migration[8.0]
  def change
    change_column :etf_price_histories, :currency, :string, limit: 10
  end
end
