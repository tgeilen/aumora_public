class EtfSyncJob < ApplicationJob
  queue_as :etf_sync

  SPREAD_HOURS = ENV.fetch("ETF_SYNC_SPREAD_HOURS", "20").to_f

  around_perform do |job, block|
    etf_ids = job.arguments.first
    options = job.arguments.second || {}

    if etf_ids.is_a?(Array)
      Rails.logger.info("[EtfSyncJob] Starting ETF sync for #{etf_ids.size} ETFs with options: #{options}")
    else
      Rails.logger.info("[EtfSyncJob] Starting ETF sync with unknown ETF count with options: #{options}")
    end

    start_time = Time.current
    block.call

    elapsed = Time.current - start_time
    Rails.logger.info("[EtfSyncJob] ETF sync job completed in #{elapsed.round(2)} seconds")
  rescue Sidekiq::Shutdown => e
    Rails.logger.info("[EtfSyncJob] Job interrupted by shutdown signal, jobs may have been partially scheduled")
    raise e
  end

  def perform(etf_ids, options = {})
    unless etf_ids.is_a?(Array)
      Rails.logger.error("[EtfSyncJob] Expected an array of ETF IDs, got: #{etf_ids.class.name}")
      return
    end

    return if etf_ids.empty?

    total = etf_ids.size
    interval = (SPREAD_HOURS * 3600 / total.to_f).seconds

    Rails.logger.info("[EtfSyncJob] Scheduling #{total} ETFs spread over #{SPREAD_HOURS}h (~#{interval.round(1)}s apart)")

    etf_ids.each_with_index do |etf_id, index|
      delay = index * interval
      if delay > 0
        EtfDataFetchJob.set(wait: delay).perform_later(etf_id, options)
      else
        EtfDataFetchJob.perform_later(etf_id, options)
      end
    end

    Rails.logger.info("[EtfSyncJob] All #{total} ETF data fetch jobs scheduled")
  end
end
