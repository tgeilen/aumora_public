class AddDayChangePctToEtfsAndAssets < ActiveRecord::Migration[8.0]
  def change
    add_column :etfs, :day_change_pct, :decimal, precision: 8, scale: 4
    add_column :assets, :day_change_pct, :decimal, precision: 8, scale: 4
  end
end
