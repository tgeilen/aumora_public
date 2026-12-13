require 'httparty'

module EtfData
  class IsharesProductCatalog
    LANDING_PAGE_URL = "https://www.ishares.com/de/individual/de/produkte/etf-produkte.html".freeze
    PRODUCT_LIST_URL = "https://www.ishares.com/de/individual/de/products/etf-product-list.ajax.json".freeze
    BASE_URL         = "https://www.ishares.com".freeze

    BROWSER_HEADERS = {
      'Accept'                    => 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language'           => 'de-DE,de;q=0.9,en;q=0.8',
      'User-Agent'                => 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
      'Accept-Encoding'           => 'gzip, deflate, br',
      'Connection'                => 'keep-alive',
      'Upgrade-Insecure-Requests' => '1',
    }.freeze

    JSON_HEADERS = {
      'Accept'            => 'application/json, text/javascript, */*; q=0.01',
      'Accept-Language'   => 'de-DE,de;q=0.9,en;q=0.8',
      'User-Agent'        => 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
      'X-Requested-With'  => 'XMLHttpRequest',
      'Referer'           => LANDING_PAGE_URL,
    }.freeze

    # Returns a Hash of { isin => absolute_product_url } for all iShares DE products.
    def fetch_isin_to_url_map
      Rails.logger.info("[IsharesProductCatalog] Establishing browser session with iShares...")

      # Step 1: visit landing page to obtain session cookies
      cookies = fetch_session_cookies
      Rails.logger.info("[IsharesProductCatalog] Session cookies: #{cookies.keys.inspect}")

      # Step 2: fetch the product list JSON with those cookies
      Rails.logger.info("[IsharesProductCatalog] Fetching product list from #{PRODUCT_LIST_URL}")

      response = HTTParty.get(
        PRODUCT_LIST_URL,
        headers: JSON_HEADERS.merge('Cookie' => serialize_cookies(cookies)),
        query: { tab: 'all', type: 'all', exchange: 'ALL', currency: 'ALL' },
        timeout: 60
      )

      Rails.logger.info("[IsharesProductCatalog] Response: HTTP #{response.code}, Content-Type: #{response.headers['content-type']}")
      Rails.logger.info("[IsharesProductCatalog] Body (first 300): #{response.body.to_s.first(300)}")

      unless response.success?
        Rails.logger.error("[IsharesProductCatalog] HTTP #{response.code} — #{response.message}")
        return {}
      end

      begin
        data = JSON.parse(response.body)
      rescue JSON::ParserError => e
        Rails.logger.error("[IsharesProductCatalog] JSON parse error: #{e.message}")
        Rails.logger.error("[IsharesProductCatalog] Full body (first 1000): #{response.body.to_s.first(1000)}")
        return {}
      end

      map = extract_isin_url_map(data)
      Rails.logger.info("[IsharesProductCatalog] Built URL map for #{map.size} ISINs")
      map
    rescue => e
      Rails.logger.error("[IsharesProductCatalog] Unexpected error: #{e.class} — #{e.message}")
      {}
    end

    def extract_isin_url_map(data)
      table = data["tableData"]

      unless table.is_a?(Hash)
        Rails.logger.error("[IsharesProductCatalog] Unexpected structure. Keys: #{data.keys.inspect}")
        Rails.logger.error("[IsharesProductCatalog] Data (first 300): #{data.inspect.first(300)}")
        return {}
      end

      columns = table["columns"] || []
      rows    = table["data"]    || []

      # Columns may be arrays [displayName, fieldName] or plain strings
      field_names = columns.map { |c| c.is_a?(Array) ? c.last.to_s : c.to_s }
      Rails.logger.info("[IsharesProductCatalog] Column field names: #{field_names.inspect}")

      isin_idx = find_index(field_names, %w[isin localExchangeIsin])
      url_idx  = find_index(field_names, %w[productPageUrl fundUrl url productUrl])

      if isin_idx.nil? || url_idx.nil?
        Rails.logger.error("[IsharesProductCatalog] Could not locate ISIN (idx=#{isin_idx}) or URL (idx=#{url_idx}) columns")
        return {}
      end

      Rails.logger.info("[IsharesProductCatalog] ISIN col: #{isin_idx}, URL col: #{url_idx}")

      map = {}
      rows.each do |row|
        next unless row.is_a?(Array)
        isin = row[isin_idx].to_s.strip
        url  = row[url_idx].to_s.strip
        next if isin.empty? || url.empty?
        map[isin] = url.start_with?('http') ? url : "#{BASE_URL}#{url}"
      end
      map
    end

    private

    def fetch_session_cookies
      response = HTTParty.get(
        LANDING_PAGE_URL,
        headers: BROWSER_HEADERS,
        timeout: 30,
        follow_redirects: true
      )
      parse_cookies(response.headers)
    rescue => e
      Rails.logger.warn("[IsharesProductCatalog] Could not fetch session cookies: #{e.message}")
      {}
    end

    def parse_cookies(headers)
      cookies = {}
      set_cookie = headers['set-cookie']
      return cookies unless set_cookie.present?

      Array(set_cookie).each do |cookie_str|
        name, value = cookie_str.split(';').first.to_s.split('=', 2)
        cookies[name.strip] = value.to_s.strip if name.present?
      end
      cookies
    end

    def serialize_cookies(cookies)
      cookies.map { |k, v| "#{k}=#{v}" }.join('; ')
    end

    def find_index(field_names, candidates)
      field_names.find_index do |name|
        candidates.any? { |c| name.downcase.include?(c.downcase) }
      end
    end
  end
end
