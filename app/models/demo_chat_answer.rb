# A recorded AI answer to one of the public demo's example prompts: the full
# event stream (tool calls, charts, text, done) as the AI service emitted it,
# replayed to guests instead of calling the AI. See DemoChatRecorder.
class DemoChatAnswer < ApplicationRecord
  validates :prompt, presence: true, uniqueness: true
  validates :group_label, presence: true

  scope :ordered, -> { order(:position) }
end
