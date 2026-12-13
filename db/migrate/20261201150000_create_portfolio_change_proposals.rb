class CreatePortfolioChangeProposals < ActiveRecord::Migration[8.0]
  def change
    create_table :portfolio_change_proposals do |t|
      t.references :portfolio, null: false, foreign_key: true
      t.jsonb :requested, null: false, default: []
      t.jsonb :operations, null: false, default: []
      t.string :status, null: false, default: "pending"
      t.datetime :resolved_at
      t.timestamps
    end
  end
end
