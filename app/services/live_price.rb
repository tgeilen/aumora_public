# LivePrice — make sure an Etf/Asset carries a recent Yahoo quote before its
# price is used for something the owner acts on (a proposed trade, a new
# position). Held instruments are refreshed every 15 minutes by PriceRefreshJob;
# everything else may only carry the last ETF-holdings sync price, which can be
# a day old (or worse, see Etf#update_holdings_from_data on hedged classes).
module LivePrice
  MAX_AGE = 30.minutes
  mattr_accessor :enabled, default: true # off in tests (no network)

  def self.ensure!(record, max_age: MAX_AGE)
    return record unless enabled
    return record if record.price_usd_at.present? && record.price_usd_at > max_age.ago

    SinglePriceRefreshJob.perform_now(record.is_a?(Etf) ? "etf" : "asset", record.id)
    record.reload
  rescue StandardError => e
    Rails.logger.warn("LivePrice: could not refresh #{record.class.name} #{record.id}: #{e.class}: #{e.message}")
    record
  end
end
