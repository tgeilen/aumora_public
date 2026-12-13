module EtfData
  module Fetchers
    class XtrackersFetcher < BaseFetcher
      def find_etf_url(etf)
        nil # holdings fetched via Yahoo Finance — no product URL needed
      end

      def fetch_etf_list
        raise NotImplementedError, "XtrackersFetcher does not support bulk ETF list fetching"
      end

      def fetch_etf_holdings(etf)
        yahoo_ticker = etf.yahoo_ticker.presence
        unless yahoo_ticker
          logger.error("[XtrackersFetcher] No yahoo_ticker for ETF #{etf.ticker} (ID: #{etf.id})")
          return nil
        end

        top_holdings = YahooFinance::Client.new.fetch_etf_top_holdings(yahoo_ticker)
        unless top_holdings.present?
          logger.error("[XtrackersFetcher] No holdings from Yahoo Finance for #{yahoo_ticker}")
          return nil
        end

        as_of_date = Date.today
        etf.holdings.where(as_of_date: as_of_date).delete_all

        new_holdings = top_holdings.filter_map do |h|
          asset = find_or_create_asset(h[:ticker], h[:name])
          next unless asset
          etf.holdings.new(asset: asset, weight: h[:weight], as_of_date: as_of_date)
        end

        EtfHolding.import new_holdings, validate: true, on_duplicate_key_ignore: true
        logger.info("[XtrackersFetcher] Saved #{new_holdings.size} holdings for ETF #{etf.ticker}")
        new_holdings
      rescue => e
        logger.error("[XtrackersFetcher] Error for ETF #{etf.ticker}: #{e.message}")
        nil
      end

      private

      def find_or_create_asset(yahoo_symbol, name)
        asset = Asset.find_by(yahoo_ticker: yahoo_symbol)
        return asset if asset

        identifier = Asset.normalize_identifier(yahoo_symbol)
        asset = Asset.find_by(identifier: identifier)
        return asset if asset

        Asset.create!(
          identifier:   identifier,
          name:         name.titleize,
          asset_type:   "equity",
          yahoo_ticker: yahoo_symbol
        )
      rescue ActiveRecord::RecordInvalid => e
        logger.error("[XtrackersFetcher] Failed to create asset #{yahoo_symbol}: #{e.message}")
        nil
      end
    end
  end
end
