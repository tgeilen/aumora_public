namespace :analytical do
  desc "Check connectivity to the analytical service"
  task health: :environment do
    url = ENV.fetch("ANALYTICAL_SERVICE_URL", "http://localhost:8000")
    puts "Pinging analytical service at #{url} ..."

    begin
      result = AnalyticalClient.health
      puts "OK — #{result.inspect}"
    rescue AnalyticalClient::Error => e
      warn "FAILED — #{e.message}"
      exit 1
    end
  end

  desc "Resolve unrecognised asset identifiers to Yahoo tickers via name search"
  task resolve_names: :environment do
    min_score = ENV.fetch("MIN_SCORE", "0.75").to_f

    assets = Asset.where(asset_type: "equity")
                  .joins(etf_holdings: { etf: :portfolio_entries })
                  .distinct
                  .map { |a| { identifier: a.identifier, name: a.name, country: a.country, security_type: "equity" } }

    puts "Resolving names for #{assets.size} unique equity assets (min_score=#{min_score})..."

    begin
      result = AnalyticalClient.resolve_names(assets, min_score: min_score)
      puts "Done — #{result["resolved"]} resolved, #{result["skipped"]} skipped (already mapped), #{result["failed"]} failed."
      puts "Re-run `analytical:refresh_fundamentals` to populate fundamentals for newly resolved tickers."
    rescue AnalyticalClient::Error => e
      warn "FAILED — #{e.message}"
      exit 1
    end
  end

  desc "Refresh fundamentals cache for all portfolios (runs up to 3 Yahoo fetch passes per ticker)"
  task refresh_fundamentals: :environment do
    passes = ENV.fetch("PASSES", "3").to_i

    securities = Portfolio.find_each.flat_map do |portfolio|
      PortfolioSnapshot.new(portfolio)
                       .to_h
                       .dig(:look_through, :securities)
                       .map { |s| s.slice(:identifier, :name, :security_type, :sector, :weight) }
    end.uniq { |s| s[:identifier] }

    puts "Refreshing fundamentals for #{securities.size} unique securities across all portfolios (#{passes} passes)..."

    begin
      result = AnalyticalClient.refresh_fundamentals(securities, passes: passes)
      puts "Done — #{result["resolved"]} / #{result["tickers_attempted"]} tickers resolved in #{result["passes_run"]} passes."
      if result["resolved"].to_i == 0
        warn "WARNING: 0 resolved — Yahoo may be rate-limiting this IP. Wait a few minutes and retry."
      end
      puts "Unresolved sample: #{result["unresolved_sample"].first(10).join(", ")}" if result["unresolved_sample"]&.any?
    rescue AnalyticalClient::Error => e
      warn "FAILED — #{e.message}"
      exit 1
    end
  end
end
