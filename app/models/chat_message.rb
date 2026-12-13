# ChatMessage — one turn in a Conversation. Assistant messages carry the event
# transcript (tool_call / artifact / text) so the UI re-renders charts on resume.
class ChatMessage < ApplicationRecord
  belongs_to :conversation

  validates :role, inclusion: { in: %w[user assistant] }
end
