class SinglePriceRefreshJob < ApplicationJob
  queue_as :default

  def perform(record_type, record_id)
    client = YahooFinance::Client.new
    now    = Time.current

    case record_type
    when "etf"
      etf = Etf.find_by(id: record_id)
      return unless etf

      ticker = etf.yahoo_ticker.presence || client.search_ticker(etf.ticker)
      etf.update_column(:yahoo_ticker, ticker) if ticker && etf.yahoo_ticker.blank?
      return unless ticker

      quote = client.fetch_quotes_with_change([ ticker ])[ticker]
      return unless quote

      price_usd = to_usd(quote[:price], quote[:currency])
      return if price_usd.nil?

      etf.update_columns(price_usd: price_usd, price_usd_at: now, day_change_pct: quote[:day_change_pct])
      Rails.logger.info("SinglePriceRefreshJob: updated ETF #{etf.ticker} → #{price_usd} USD (from #{quote[:currency]})")

    when "asset"
      asset = Asset.find_by(id: record_id)
      return unless asset

      ticker = asset.yahoo_ticker.presence || YahooFinance::Client.resolve_ticker(asset.identifier)
      return unless ticker

      quote = client.fetch_quotes_with_change([ ticker ])[ticker]
      return unless quote

      price_usd = to_usd(quote[:price], quote[:currency])
      return if price_usd.nil?

      asset.update_columns(price_usd: price_usd, price_usd_at: now, day_change_pct: quote[:day_change_pct])
      Rails.logger.info("SinglePriceRefreshJob: updated Asset #{asset.identifier} → #{price_usd} USD (from #{quote[:currency]})")
    end
  rescue => e
    Rails.logger.error("SinglePriceRefreshJob(#{record_type}:#{record_id}): #{e.message}")
  end

  private

  def to_usd(price, currency)
    return price if currency.blank? || currency.upcase == "USD"

    converted = ExchangeRate.convert_to_usd(price, currency)
    if converted.nil?
      Rails.logger.warn("SinglePriceRefreshJob: no exchange rate for #{currency}, skipping price update")
    end
    converted
  end
end
