namespace :assets do
  desc "Update normalized USD prices for all assets"
  task update_normalized_prices: :environment do
    puts "Ensuring exchange rates are up-to-date..."
    result = ExchangeRateService.ensure_updated_rates
    
    if result[:success]
      puts "Exchange rates are current. Proceeding with price normalization..."
      
      count = Asset.update_all_normalized_prices
      
      puts "Updated normalized USD prices for #{count} assets."
      
      # Get asset counts by type
      equity_count = Asset.where(asset_type: 'equity').count
      bond_count = Asset.where(asset_type: 'bond').count
      
      # Get stats on price coverage
      total_assets = Asset.count
      assets_with_price = Asset.where.not(price: nil).count
      assets_with_usd_price = Asset.where.not(price_usd: nil).count
      
      puts "\nAsset Statistics:"
      puts "----------------"
      puts "Total assets: #{total_assets}"
      puts "Assets with prices: #{assets_with_price} (#{(assets_with_price.to_f / total_assets * 100).round(1)}%)"
      puts "Assets with USD prices: #{assets_with_usd_price} (#{(assets_with_usd_price.to_f / total_assets * 100).round(1)}%)"
      puts "Equity assets: #{equity_count}"
      puts "Bond assets: #{bond_count}"
    else
      puts "Failed to update exchange rates: #{result[:error]}"
      exit 1
    end
  end

  # Relabels equities that were mislabelled `bond` by the parser-routing bug
  # (see asset misclassification fix). DRY RUN by default — set APPLY=1 to commit.
  #
  #   rails assets:reclassify            # preview only
  #   APPLY=1 rails assets:reclassify    # apply Tier 1
  #
  # Tier 1 (high confidence, auto-applied with APPLY=1): assets held DIRECTLY that
  #   are typed `bond`. A directly-bought holding labelled a bond is the reported
  #   symptom, and direct holdings are virtually always equities.
  # Tier 2 (reported only): bond-typed assets whose name has no bond markers — a
  #   heuristic with false positives (e.g. "CITIBANK NA"), so NOT auto-applied.
  #   Re-syncing ETFs after this fix corrects constituents authoritatively.
  desc "Reclassify bond-mislabelled equities. DRY RUN unless APPLY=1."
  task reclassify: :environment do
    apply = ENV["APPLY"] == "1"
    puts apply ? "== APPLYING ==" : "== DRY RUN (set APPLY=1 to commit) =="

    direct_ids   = PortfolioAssetEntry.distinct.pluck(:asset_id)
    direct_bonds = Asset.where(id: direct_ids, asset_type: "bond")
    puts "\nTier 1 — directly-held assets typed 'bond' -> 'equity': #{direct_bonds.count}"
    direct_bonds.each { |a| puts "  #{a.identifier.to_s.ljust(12)} #{a.name}" }

    if apply && direct_bonds.exists?
      n = Asset.where(id: direct_bonds.ids).update_all(asset_type: "equity", updated_at: Time.current)
      puts "  -> reclassified #{n} assets to equity."
    end

    bond_markers = /MTN|REGS|REG S|GOVERNMENT|TREAS| BND|BILL|NOTE|UMBS|FNMA|GNMA|FGOLD|FHLMC|ESCROW|144A|FRN|\bNA\b|\bLP\b|\d{2,}|%/
    tier2 = Asset.where(asset_type: "bond").reject { |a| a.name.to_s.upcase.match?(bond_markers) }
    puts "\nTier 2 — bond-typed assets with no bond-name markers (review manually): #{tier2.size}"
    tier2.first(20).each { |a| puts "  #{a.identifier.to_s.ljust(12)} #{a.industry.to_s.ljust(24)} #{a.name.to_s[0, 30]}" }
    puts "  (not auto-applied — re-sync ETFs to correct constituents authoritatively)"
  end
end 