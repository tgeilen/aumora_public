class CreateConversations < ActiveRecord::Migration[8.0]
  def change
    create_table :conversations do |t|
      t.references :portfolio, null: false, foreign_key: true
      t.string :title, null: false
      t.timestamps
    end

    create_table :chat_messages do |t|
      t.references :conversation, null: false, foreign_key: true
      t.string :role, null: false
      t.text :content
      # The assistant transcript (tool_call / artifact / text events) so charts
      # re-render on resume; empty for user messages.
      t.jsonb :events, null: false, default: []
      t.timestamps
    end
  end
end
