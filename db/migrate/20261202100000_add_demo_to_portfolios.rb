class AddDemoToPortfolios < ActiveRecord::Migration[8.0]
  def change
    add_column :portfolios, :demo, :boolean, null: false, default: false
  end
end
