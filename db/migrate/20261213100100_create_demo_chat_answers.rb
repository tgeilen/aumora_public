class CreateDemoChatAnswers < ActiveRecord::Migration[8.0]
  def change
    # Recorded AI answers the public demo replays for its example prompts.
    create_table :demo_chat_answers do |t|
      t.string :prompt, null: false
      t.string :group_label, null: false
      t.integer :position, null: false, default: 0
      t.jsonb :events, null: false, default: []
      t.datetime :recorded_at, null: false
      t.timestamps
    end
    add_index :demo_chat_answers, :prompt, unique: true
  end
end
