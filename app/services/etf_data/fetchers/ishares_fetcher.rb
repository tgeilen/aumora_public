require 'nokogiri'
require 'creek'
require 'csv'

module EtfData
  module Fetchers
    class IsharesFetcher < BaseFetcher
      JUSTETF_BASE_URL = "https://www.justetf.com/en/etf-profile.html".freeze
      HOLDINGS_API_URL = "https://www.ishares.com/varnish-api/uk-retail01-product-data/product-data/api/v2/get-product-data".freeze
      HOLDINGS_API_PARAMS = {
        appSubType: 'ISHARES', appType: 'PRODUCT_PAGE', component: 'holdings.all',
        locale: 'de_DE', targetSite: 'de-ishares-v2', userType: 'individual', excludeContent: 'true'
      }.freeze
      USER_AGENT = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'.freeze
      # Datapoints that are not per-holding columns.
      COLUMN_KEYS_SKIPPED = %w[asOfDate dateList].freeze
      # Fallback headers (the old German export) if the API ever omits a label.
      LEGACY_HEADERS = {
        'ticker' => 'Emittententicker', 'issueName' => 'Name', 'sectorName' => 'Sektor',
        'assetClass' => 'Anlageklasse', 'marketValue' => 'Marktwert', 'holdingPercent' => 'Gewichtung (%)',
        'notionalValue' => 'Nominalwert', 'unitsHeld' => 'Nominale', 'parValue' => 'Par Value',
        'unitPrice' => 'Kurs', 'countryOfRisk' => 'Standort', 'exchange' => 'Börse',
        'duration' => 'Duration', 'maturityDate' => 'Fälligkeit', 'couponRate' => 'Kupon',
        'marketCurrencyCode' => 'Marktwährung', 'issueDate' => 'Daten per:', 'isin' => 'ISIN'
      }.freeze
      
      def initialize(provider)
        super
        @rate_limited = false
      end
      
      def rate_limited?
        @rate_limited
      end
      
      def fetch_etf_list(file_path = nil)
        unless file_path
          # If no file provided, download from iShares website (would need to be implemented)
          raise ArgumentError, "A file path must be provided for now"
        end
        
        process_etf_list_file(file_path)
      end
      
      def find_etf_url(etf)
        @rate_limited = false

        return etf.specific_url if etf.specific_url.present?

        isin = etf.formatted_metadata["isin"]
        unless isin.present?
          logger.error("Cannot find URL for ETF #{etf.ticker} (ID: #{etf.id}): No ISIN in metadata")
          return nil
        end

        justetf_url = "#{JUSTETF_BASE_URL}?isin=#{isin}"
        logger.info("Looking up iShares URL for ETF #{etf.ticker} (ISIN: #{isin}) via JustETF")

        success, result = EtfData::RateLimiter.with_rate_limiting('justetf') do
          HTTParty.get(justetf_url, headers: {
            'User-Agent' => 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
            'Accept-Language' => 'en-US,en;q=0.9',
          }, timeout: 20)
        end

        unless success
          logger.error("JustETF request failed for ETF #{etf.ticker}: #{result}")
          @rate_limited = result.is_a?(String) || (result.respond_to?(:response) && result.response&.code.to_i == 429)
          return nil
        end

        response = result

        unless response.success?
          logger.error("JustETF HTTP #{response.code} for ETF #{etf.ticker} (ISIN: #{isin})")
          @rate_limited = response.code.to_i == 429
          return nil
        end

        page = Nokogiri::HTML(response.body)
        product_url_element = page.css('#provider-button').first

        unless product_url_element
          logger.error("No #provider-button found on JustETF page for ETF #{etf.ticker} (ISIN: #{isin})")
          return nil
        end

        product_url = product_url_element['href']
        etf.update_column(:specific_url, product_url)
        logger.info("Found iShares product URL for ETF #{etf.ticker}: #{product_url}")
        product_url
      end
      
      # iShares product pages are rendered client-side since ~Sep 2026, so the old
      # HTML scrape (download link + header price) finds nothing. Holdings now come
      # from the JSON API behind the page's holdings table. We render that JSON
      # back into the legacy German CSV layout so both parsers and
      # Etf#update_holdings_from_data stay unchanged. Prices come from PriceRefreshJob.
      def fetch_etf_holdings(etf)
        @rate_limited = false

        portfolio_id = self.class.portfolio_id_from_url(etf.specific_url)
        unless portfolio_id
          logger.error("Cannot fetch holdings for ETF #{etf.ticker} (ID: #{etf.id}): no iShares portfolio id in URL #{etf.specific_url.inspect}")
          return nil
        end

        api_url = "#{HOLDINGS_API_URL}?#{HOLDINGS_API_PARAMS.merge(portfolioId: portfolio_id).to_query}"
        logger.info("Fetching holdings for ETF #{etf.ticker} (portfolio #{portfolio_id}) from holdings API")

        success, result = EtfData::RateLimiter.with_rate_limiting('ishares') do
          HTTParty.get(api_url, headers: { 'User-Agent' => USER_AGENT, 'Accept' => 'application/json' }, timeout: 30)
        end

        unless success
          logger.error("Holdings API request failed for ETF #{etf.ticker}: #{result.is_a?(String) ? result : "#{result.class.name} - #{result.message}"}")
          @rate_limited = result.is_a?(String) || (result.respond_to?(:response) && result.response&.code.to_i == 429)
          return nil
        end

        unless result.success?
          logger.error("Holdings API HTTP #{result.code} for ETF #{etf.ticker} (ID: #{etf.id}): #{result.body.to_s[0, 200]}")
          @rate_limited = result.code.to_i == 429
          return nil
        end

        csv_content = self.class.holdings_json_to_csv(result.body)
        unless csv_content
          logger.error("Holdings API returned no holdings table for ETF #{etf.ticker} (ID: #{etf.id})")
          return nil
        end

        csv_path = create_temp_directory.join("#{etf.ticker}_holdings.csv")
        File.write(csv_path, csv_content)
        save_csv_for_header_analysis(etf, csv_path)

        parser = determine_parser_for_etf(etf)
        logger.debug("Using parser #{parser.class.name} for ETF #{etf.ticker}")

        begin
          holdings_data = parser.parse(csv_path.to_s)

          if holdings_data.empty?
            logger.error("Parser returned empty holdings data for ETF #{etf.ticker} (ID: #{etf.id})")
            return nil
          end

          as_of_date = parser.as_of_date || Date.today
          logger.info("Successfully parsed #{holdings_data.size} holdings for ETF #{etf.ticker} (as of #{as_of_date})")
          etf.update_holdings_from_data(holdings_data, as_of_date)
          holdings_data
        rescue => e
          logger.error("Error parsing holdings for ETF #{etf.ticker} (ID: #{etf.id}): #{e.class.name} - #{e.message}")
          logger.error(e.backtrace.join("\n"))
          nil
        end
      end

      # "…/produkte/251801/slug?…" and the "…/produkte//332475/?…" variant
      # some JustETF provider links carry.
      def self.portfolio_id_from_url(url)
        url.to_s[%r{/(?:produkte|products)/+(\d+)}, 1]
      end

      # Turn the holdings API's columnar JSON into the CSV layout of the old
      # "Fondspositionen" download: a "Fondsposition per" line, a blank line, a
      # header row of German labels, then one row per holding. Cells use the API's
      # German-formatted values, which is exactly what the old export contained;
      # the weight keeps full precision. Returns nil if there is no holdings table.
      def self.holdings_json_to_csv(json)
        data = JSON.parse(json)
        points = data.dig('componentsByNameMap', 'holdings', 'containersByNameMap', 'all', 'dataPointsByNameMap')
        return nil unless points.is_a?(Hash)

        columns = points.select { |key, point| COLUMN_KEYS_SKIPPED.exclude?(key) && point['value'].is_a?(Array) }
        return nil if columns.empty?

        row_count = columns.values.map { |point| point['value'].size }.max
        return nil if row_count.to_i.zero?

        # Raw value is YYYYMMDD; emit ISO so BaseParser#parse_date reads it without
        # tripping over German month names ("Okt", "März").
        raw_as_of = points.dig('asOfDate', 'value').to_s
        as_of = raw_as_of.match?(/\A\d{8}\z/) ? Date.strptime(raw_as_of, '%Y%m%d').iso8601 : nil
        headers = columns.map { |key, point| point['label'].presence || LEGACY_HEADERS.fetch(key, key) }

        # The parsers' as-of regex requires the date in quotes, so this line is
        # written by hand (CSV.generate would leave it unquoted).
        preamble = as_of ? %(Fondsposition per,"#{as_of}"\n \n) : " \n"
        preamble + CSV.generate do |csv|
          csv << headers
          row_count.times do |i|
            csv << columns.map { |key, point| holdings_cell(key, point, i) }
          end
        end
      rescue JSON::ParserError
        nil
      end

      def self.holdings_cell(key, point, index)
        if key == 'holdingPercent'
          raw = point['value'][index]
          return raw.to_s.tr('.', ',') if raw.is_a?(Numeric)
        end
        formatted = point['formattedValue']
        value = formatted.is_a?(Array) ? formatted[index] : point['value'][index]
        value.nil? ? '-' : value.to_s
      end
      private_class_method :holdings_cell

      # Process a local ETF holdings file
      def process_holdings_file(ticker, file_path)
        # Find the ETF by ticker
        etf = Etf.find_by(ticker: ticker)
        
        unless etf
          logger.error("Cannot process holdings file: ETF #{ticker} not found")
          return nil
        end
        
        logger.info("Processing holdings file for ETF #{ticker} from local file: #{file_path}")
        
        # Save a copy of the CSV file for header analysis
        save_csv_for_header_analysis(etf, file_path) if etf
        
        begin
          # Choose appropriate parser
          parser = determine_parser_for_etf(etf)
          logger.debug("Using parser #{parser.class.name} for ETF #{ticker}")
          
          # Parse the file
          holdings_data = parser.parse(file_path)
          
          if holdings_data.empty?
            logger.error("Parser returned empty holdings data for ETF #{ticker}")
            return nil
          end
          
          logger.info("Successfully parsed #{holdings_data.size} holdings for ETF #{ticker}")
          
          # Save to database
          as_of_date = parser.as_of_date || Date.today
          logger.info("Saving holdings for ETF #{ticker} with as_of_date: #{as_of_date}")
          
          etf.update_holdings_from_data(holdings_data, as_of_date)
          
          # Return the data
          return holdings_data
        rescue => e
          logger.error("Error processing holdings file for ETF #{ticker}: #{e.class.name} - #{e.message}")
          logger.error(e.backtrace.join("\n"))
          return nil
        end
      end
      
      private
      
      def process_etf_list_file(file_path)
        logger.info("Processing ETF list file: #{file_path}")
        workbook = Creek::Book.new(file_path)
        sheet = workbook.sheets.first
        rows = sheet.simple_rows
        
        # Skip header row
        rows.shift
        
        etfs = []
        
        rows.each do |row|
          # Extract data from row (adjust indices as needed based on the file format)
          ticker = row["A"]
          name = row["B"]
          isin = row["C"]
          
          # Skip if required data is missing
          unless ticker.present? && name.present? && isin.present?
            logger.warn("Skipping row with missing data: #{row}")
            next
          end
          
          # Create or update ETF record
          etf = Etf.find_or_initialize_by(ticker: ticker)
          etf.name = name
          etf.provider = provider
          etf.metadata = {
            isin: isin,
            source_file: File.basename(file_path),
            imported_at: Time.current
          }
          
          if etf.save
            logger.info("#{etf.new_record? ? 'Created' : 'Updated'} ETF: #{ticker} (#{name})")
            etfs << etf
          else
            logger.error("Failed to save ETF #{ticker}: #{etf.errors.full_messages.join(', ')}")
          end
        end
        
        logger.info("Processed #{etfs.size} ETFs from file")
        etfs
      end
      
      def determine_parser_for_etf(etf)
        # Try to determine if this is a bond ETF based on name or ticker
        # NB: keep these specific to fixed income. Broad terms like 'yield' match
        # dividend/high-yield *equity* ETFs and misroute them to the bond parser.
        bond_keywords = ['bond', 'treasury', 'government', 'corporate', 'duration', 'gilt', 'anleihe']
        
        is_bond = false
        
        # Check ETF name for bond keywords
        if etf.name.present?
          is_bond = bond_keywords.any? { |keyword| etf.name.downcase.include?(keyword) }
        end
        
        # Check asset class in metadata if available
        unless is_bond
          asset_class = etf.formatted_metadata["asset_class"]
          is_bond = asset_class == "Bond" || asset_class == "Anleihen" if asset_class.present?
        end
        
        # Use appropriate parser based on determination
        if is_bond
          logger.debug("Using bond parser for ETF #{etf.ticker} based on ETF characteristics")
          EtfData::Parsers::IsharesBondParser.new
        else
          logger.debug("Using equity parser for ETF #{etf.ticker} (default)")
          EtfData::Parsers::IsharesEquityParser.new
        end
      end
      
      def create_temp_directory
        temp_dir = Rails.root.join('tmp', 'etf_data')
        FileUtils.mkdir_p(temp_dir)
        temp_dir
      end
      
      # Save a copy of the CSV file for header analysis
      def save_csv_for_header_analysis(etf, source_path)
        # Create directory if it doesn't exist
        analysis_dir = Rails.root.join('tmp', 'csv_headers_analysis')
        FileUtils.mkdir_p(analysis_dir)
        
        # Create a filename with timestamp to avoid overwrites
        timestamp = Time.current.strftime('%Y%m%d_%H%M%S')
        target_path = analysis_dir.join("#{etf.ticker}_#{timestamp}.csv")
        
        # Copy the file
        begin
          FileUtils.cp(source_path, target_path)
          logger.info("Saved copy of CSV file for header analysis: #{target_path}")
        rescue => e
          logger.error("Failed to save CSV copy for header analysis: #{e.message}")
        end
      end
    end
  end
end 