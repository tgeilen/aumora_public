# Conversation — a persisted chat thread for a portfolio (ROADMAP M3). Holds the
# message history so the user can switch between and resume conversations.
class Conversation < ApplicationRecord
  belongs_to :portfolio
  has_many :chat_messages, -> { order(:id) }, dependent: :destroy

  validates :title, presence: true

  def message_count
    chat_messages.size
  end
end
