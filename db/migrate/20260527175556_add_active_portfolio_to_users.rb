class AddActivePortfolioToUsers < ActiveRecord::Migration[8.0]
  def change
    add_reference :users, :active_portfolio, null: true, foreign_key: { to_table: :portfolios }
  end
end
