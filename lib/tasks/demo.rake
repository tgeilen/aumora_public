namespace :demo do
  desc "Set up the public demo: the shared demo account, its sample portfolio, and recorded chat answers"
  task setup: :environment do
    user = PublicDemo.user
    portfolio = PublicDemo.portfolio(user)
    puts "Demo account ##{user.id}, portfolio ##{portfolio.id} (#{portfolio.portfolio_entries.count} ETFs, " \
         "#{portfolio.portfolio_asset_entries.count} stocks)"
    Rake::Task["demo:record"].invoke
  end

  desc "Record the public demo's chat answers with the real AI (keeps a prompt's old answer if its run fails)"
  task record: :environment do
    result = DemoChatRecorder.new.call
    result[:recorded].each { |p| puts "  ok      #{p}" }
    result[:failed].each { |p, why| puts "  FAILED  #{p} — #{why}" }
    puts "#{result[:recorded].size} recorded, #{result[:failed].size} failed"
  end
end
