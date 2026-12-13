namespace :ishares do
  desc "Sync historical NAV data from iShares product pages into etf_price_histories"
  task sync_nav_history: :environment do
    fetcher = IsharesNavFetcher.new

    etfs_with_url = Etf.where.not(specific_url: nil)
    total         = etfs_with_url.count
    puts "Syncing iShares NAV history for #{total} ETFs with product URLs..."

    synced   = 0
    skipped  = 0
    failed   = 0

    etfs_with_url.find_each.with_index(1) do |etf, i|
      count = fetcher.sync(etf)

      if count > 0
        synced += 1
        puts "[#{i}/#{total}] #{etf.ticker} → #{count} rows upserted"
      else
        skipped += 1
        puts "[#{i}/#{total}] #{etf.ticker} → no data (page may be 404)"
      end

      sleep 0.4
    rescue => e
      failed += 1
      puts "[#{i}/#{total}] #{etf.ticker} → ERROR: #{e.message}"
    end

    puts "\nDone: #{synced} synced, #{skipped} skipped, #{failed} errors out of #{total}"
  end
end
