namespace :yahoo do
  desc "Resolve and persist yahoo_ticker for all ETFs that don't have one yet"
  task resolve_tickers: :environment do
    client = YahooFinance::Client.new

    etfs  = Etf.where(yahoo_ticker: nil)
    total = etfs.count
    puts "Resolving Yahoo tickers for #{total} ETFs..."

    resolved   = 0
    by_ticker  = 0
    by_isin    = 0
    failed     = 0

    etfs.find_each.with_index(1) do |etf, i|
      isin   = etf.metadata&.dig("isin")
      ticker = nil
      via    = nil

      # 1. Try bare ticker first (fast, exact)
      ticker = client.search_ticker(etf.ticker)
      via    = "ticker" if ticker

      # 2. Fall back to ISIN search
      if ticker.nil? && isin.present?
        ticker = client.search_ticker_by_isin(isin)
        via    = "ISIN" if ticker
      end

      if ticker
        etf.update_column(:yahoo_ticker, ticker)
        resolved += 1
        via == "ticker" ? by_ticker += 1 : by_isin += 1
        puts "[#{i}/#{total}] #{etf.ticker} → #{ticker} (via #{via})"
      else
        failed += 1
        puts "[#{i}/#{total}] #{etf.ticker} (ISIN: #{isin || '—'}) → not found"
      end

      sleep 0.3
    end

    puts "\nDone: #{resolved} resolved (#{by_ticker} by ticker, #{by_isin} by ISIN), #{failed} not found out of #{total}"
  end
end
