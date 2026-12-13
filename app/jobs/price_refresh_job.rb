class PriceRefreshJob < ApplicationJob
  queue_as :default

  def perform(portfolio_id = nil)
    @client = YahooFinance::Client.new
    @portfolio_id = portfolio_id

    etf_map   = build_etf_ticker_map
    asset_map = build_asset_ticker_map

    all_symbols = etf_map.keys + asset_map.keys
    if all_symbols.empty?
      Rails.logger.info("PriceRefreshJob: no symbols to refresh")
      return
    end

    updated = 0
    now     = Time.current

    all_symbols.each_slice(100) do |batch|
      quotes = @client.fetch_quotes_with_change(batch)

      quotes.each do |symbol, data|
        price_usd      = to_usd(data[:price], data[:currency])
        day_change_pct = data[:day_change_pct]

        next if price_usd.nil?

        if (etf_id = etf_map[symbol])
          Etf.where(id: etf_id).update_all(price_usd: price_usd, price_usd_at: now, day_change_pct: day_change_pct)
          updated += 1
        elsif (asset_id = asset_map[symbol])
          Asset.where(id: asset_id).update_all(price_usd: price_usd, price_usd_at: now, day_change_pct: day_change_pct)
          updated += 1
        end
      end
    end

    Rails.logger.info("PriceRefreshJob: updated #{updated} prices")

    # Scheduled runs re-key the price-dependent views: pre-compute them now.
    # (A portfolio's manual refresh enqueues its own warm-up.)
    PortfolioCacheWarmJob.perform_later if @portfolio_id.nil? && updated.positive?
  end

  private

  def build_etf_ticker_map
    scope   = @portfolio_id ? PortfolioEntry.where(portfolio_id: @portfolio_id) : PortfolioEntry
    etf_ids = scope.distinct.pluck(:etf_id)
    Etf.where(id: etf_ids).each_with_object({}) do |etf, map|
      ticker = etf.yahoo_ticker.presence || resolve_and_persist_etf_ticker(etf)
      map[ticker] = etf.id if ticker.present?
    end
  end

  def build_asset_ticker_map
    scope     = @portfolio_id ? PortfolioAssetEntry.where(portfolio_id: @portfolio_id) : PortfolioAssetEntry
    asset_ids = scope.distinct.pluck(:asset_id)
    Asset.where(id: asset_ids).each_with_object({}) do |asset, map|
      ticker = asset.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(asset.identifier)
      map[ticker] = asset.id if ticker.present?
    end
  end

  # Returns the USD-converted price, or nil if the exchange rate is missing.
  # Never falls back to the raw foreign-currency value to avoid silent corruption.
  def to_usd(price, currency)
    return price if currency.blank? || currency.upcase == "USD"

    converted = ExchangeRate.convert_to_usd(price, currency)
    if converted.nil?
      Rails.logger.warn("PriceRefreshJob: no exchange rate for #{currency}, skipping price update")
    end
    converted
  end

  def resolve_and_persist_etf_ticker(etf)
    resolved = @client.search_ticker(etf.ticker)
    etf.update_column(:yahoo_ticker, resolved) if resolved
    resolved
  end
end
