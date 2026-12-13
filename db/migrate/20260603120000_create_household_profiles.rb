class CreateHouseholdProfiles < ActiveRecord::Migration[8.0]
  def change
    create_table :household_profiles do |t|
      t.references :user, null: false, foreign_key: true, index: { unique: true }
      # Durable facts about the owner (goals, risk tolerance, constraints,
      # preferences), AI-managed and fed back into the chat context.
      t.jsonb :memory, null: false, default: {}

      t.timestamps
    end
  end
end
