# HouseholdProfile — what Aumora remembers about the owner across sessions
# (goals, risk tolerance, constraints, preferences). Pillar D "household memory":
# the advisor isn't amnesiac each session. AI-managed: the model persists durable
# facts via a tool, and they're fed back into the chat context.
class HouseholdProfile < ApplicationRecord
  belongs_to :user

  # Merge new facts into memory (string keys; later writes win). Blank values
  # delete the key, so the model can forget something on request.
  def merge_facts(facts)
    merged = (memory || {}).merge(facts.to_h.transform_keys(&:to_s))
    self.memory = merged.reject { |_, v| v.to_s.strip.empty? }
  end
end
