# Use this file to easily define all of your cron jobs.
# Learn more: http://github.com/javan/whenever

set :environment, ENV['RAILS_ENV'] || 'development'
set :output, "#{path}/log/cron.log"

# Live price refresh - every 15 minutes on weekdays during market hours (8 AM - 10 PM UTC)
every '*/15 8-22 * * 1-5' do
  runner "PriceRefreshJob.perform_later"
end

# ETF composition sync - weekly on Saturday at 4 AM UTC
every :saturday, at: '4:00 am' do
  runner "ScheduledEtfSyncJob.perform_later"
end
