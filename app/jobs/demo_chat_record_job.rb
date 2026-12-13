# Re-records the public demo's chat answers so their figures follow prices.
class DemoChatRecordJob < ApplicationJob
  queue_as :default

  def perform
    result = DemoChatRecorder.new.call
    Rails.logger.info("[DemoChatRecordJob] recorded #{result[:recorded].size}, failed #{result[:failed].size}")
  end
end
