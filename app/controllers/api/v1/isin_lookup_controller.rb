module Api
  module V1
    class IsinLookupController < BaseController
      def show
        isin = params[:isin]&.strip&.upcase

        unless valid_isin?(isin)
          return render json: { error: 'Invalid ISIN format' }, status: :unprocessable_entity
        end

        # 1. Check ETF table by ISIN stored in metadata
        etf = Etf.where("metadata->>'isin' = ?", isin).first
        if etf
          SinglePriceRefreshJob.perform_later('etf', etf.id)
          return render json: etf_response(etf, found_in_db: true)
        end

        # 2. Resolve via OpenFIGI
        figi = OpenFigiService.lookup(isin)
        unless figi
          return render json: { error: "Could not resolve ISIN #{isin}. It may not be in our database yet." }, status: :not_found
        end

        # 3. ETF type: find in DB or create via provider-specific fetcher
        if figi[:security_type] == 'etf'
          etf = Etf.find_by(ticker: figi[:ticker])
          if etf
            SinglePriceRefreshJob.perform_later('etf', etf.id)
            return render json: etf_response(etf, found_in_db: true)
          end

          provider = detect_etf_provider(figi[:yahoo_ticker])
          unless provider
            return render json: {
              error: "ETF #{figi[:ticker]} (#{figi[:name]}) provider is not supported yet."
            }, status: :not_found
          end

          etf = Etf.create!(
            ticker:          figi[:ticker],
            name:            figi[:name],
            provider:        provider,
            yahoo_ticker:    figi[:yahoo_ticker],
            metadata:        { isin: isin },
            last_updated_at: Time.current
          )
          EtfDataFetchJob.perform_later(etf.id, { 'force_fetch' => true })
          SinglePriceRefreshJob.perform_later('etf', etf.id)
          return render json: etf_response(etf, found_in_db: false)
        end

        # 4. Equity/bond asset: find or create
        identifier = Asset.normalize_identifier(figi[:ticker])
        asset = Asset.find_by(identifier: identifier)
        created = false

        if asset
          # Correct a stale classification from an authoritative ISIN resolution
          # (e.g. an equity previously mislabelled 'bond' by an ETF sync).
          if figi[:security_type] == 'equity' && asset.asset_type != 'equity'
            asset.update_columns(asset_type: 'equity')
          end
        else
          if figi[:security_type] == 'equity'
            profile = YahooFinance::Client.new.fetch_asset_profile(figi[:yahoo_ticker])
            country = IsinLookupController.country_from_isin(isin)
          end

          asset = Asset.create!(
            identifier:   identifier,
            name:         figi[:name],
            asset_type:   figi[:security_type],
            yahoo_ticker: figi[:yahoo_ticker],
            industry:     profile&.dig(:sector),
            country:      country,
          )
          created = true
        end

        SinglePriceRefreshJob.perform_later('asset', asset.id)
        render json: asset_response(asset, found_in_db: !created)
      rescue ActiveRecord::RecordInvalid => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      private

      ISIN_COUNTRY_CODES = {
        'US' => 'Vereinigte Staaten', 'GB' => 'United Kingdom',        'FR' => 'France',
        'DE' => 'Germany',            'JP' => 'Japan',                  'CH' => 'Schweiz',
        'NL' => 'Niederlande',        'SE' => 'Schweden',               'IT' => 'Italien',
        'ES' => 'Spanien',            'DK' => 'Dänemark',               'NO' => 'Norwegen',
        'FI' => 'Finnland',           'BE' => 'Belgien',                'AT' => 'Österreich',
        'AU' => 'Australien',         'CA' => 'Kanada',                 'HK' => 'Hongkong',
        'CN' => 'China',              'KR' => 'Korea',                  'IN' => 'Indien',
        'BR' => 'Brasilien',          'ZA' => 'Südafrika',              'SG' => 'Singapur',
        'IE' => 'Irland',             'LU' => 'Luxemburg',              'PT' => 'Portugal',
        'PL' => 'Polen',              'CZ' => 'Tschechien',             'TW' => 'Taiwan',
        'MX' => 'Mexiko',             'AR' => 'Argentinien',            'RU' => 'Russland',
        'IL' => 'Israel',             'SA' => 'Saudi-Arabien',          'AE' => 'Ver. Arabische Emirate',
      }.freeze

      def self.country_from_isin(isin)
        ISIN_COUNTRY_CODES[isin[0..1]]
      end

      def detect_etf_provider(yahoo_ticker)
        return nil if yahoo_ticker.blank?

        response = YahooFinance::Client.get(YahooFinance::Client::SEARCH_URL, {
          query: { q: yahoo_ticker, quotesCount: 5, newsCount: 0 },
          headers: YahooFinance::Client::HEADERS,
          timeout: 10
        })
        return nil unless response.success?

        quotes = response.parsed_response['quotes'] || []
        quote = quotes.find { |q| q['symbol'] == yahoo_ticker } || quotes.first
        name = (quote&.dig('longname') || quote&.dig('shortname') || '').downcase

        if name.include?('xtrackers') || name.include?('xtracker')
          EtfProvider.find_or_create_by!(name: 'Xtrackers')
        elsif name.include?('ishares')
          EtfProvider.find_by(name: 'iShares')
        else
          nil
        end
      rescue => e
        Rails.logger.error("[IsinLookup] detect_etf_provider failed for #{yahoo_ticker}: #{e.message}")
        nil
      end

      def valid_isin?(isin)
        isin.present? && isin.match?(/\A[A-Z]{2}[A-Z0-9]{10}\z/)
      end

      def etf_response(etf, found_in_db:)
        { type: 'etf', id: etf.id, ticker: etf.ticker, name: etf.name, found_in_db: found_in_db }
      end

      def asset_response(asset, found_in_db:)
        { type: 'asset', id: asset.id, ticker: asset.identifier, name: asset.name, asset_type: asset.asset_type, found_in_db: found_in_db }
      end
    end
  end
end
