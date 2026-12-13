module YahooFinance
  class Client
    include HTTParty

    CHART_URL  = "https://query1.finance.yahoo.com/v8/finance/chart"
    SEARCH_URL = "https://query2.finance.yahoo.com/v1/finance/search"
    HEADERS    = { "User-Agent" => "Mozilla/5.0", "Accept" => "application/json" }.freeze
    LIVE_PRICE_TTL = 30.minutes

    # Maps Yahoo Finance sector names → iShares sector taxonomy (stored in German in asset.industry)
    YAHOO_SECTOR_TO_ISHARES = {
      "Technology"              => "Technologie",
      "Communication Services"  => "Kommunikation",
      "Consumer Cyclical"       => "Zyklische Konsumgüter",
      "Consumer Defensive"      => "Nicht-zyklische Konsumgüter",
      "Healthcare"              => "Gesundheitsversorgung",
      "Financial Services"      => "Finanzinstitute",
      "Industrials"             => "Industrie",
      "Basic Materials"         => "Materialien",
      "Energy"                  => "Energie",
      "Real Estate"             => "Immobilien",
      "Utilities"               => "Versorger"
    }.freeze


    # Major exchange suffix priority — lower is preferred.
    EXCHANGE_PRIORITY = {
      nil  => 1,  # US (NYSEArca, NASDAQ, BATS)
      "DE" => 2,  # XETRA
      "L"  => 3,  # London
      "AS" => 4,  # Euronext Amsterdam
      "PA" => 5,  # Euronext Paris
      "MI" => 6,  # Borsa Italiana
      "SW" => 7,  # SIX Swiss
      "F"  => 8   # Frankfurt (regional, lower priority than XETRA)
    }.freeze

    # Fetch current prices for a list of Yahoo ticker symbols.
    # Returns { "AAPL" => 189.45, "IWDA.L" => 98.12, ... }
    def fetch_quotes(symbols)
      fetch_quotes_with_change(symbols).transform_values { |v| v[:price] }
    end

    # Fetch current price + daily change % for a list of Yahoo ticker symbols.
    # Uses the v8 chart API (same as fetch_historical) — no auth required.
    # Returns { "AAPL" => { price: 189.45, day_change_pct: 1.23 }, ... }
    def fetch_quotes_with_change(symbols)
      return {} if symbols.blank?

      symbols.each_with_object({}) do |symbol, result|
        data = fetch_single_quote(symbol)
        result[symbol] = data if data
      end
    end

    # Fetch daily closing prices for a single symbol over a date range.
    # Returns [{ date: Date, close: Float }, ...]
    def fetch_historical(symbol, from:, to: Time.current)
      response = self.class.get("#{CHART_URL}/#{symbol.gsub('^', '%5E')}", {
        query: { interval: "1d", period1: from.to_i, period2: to.to_i },
        headers: HEADERS,
        timeout: 15
      })

      unless response.success?
        Rails.logger.warn("YahooFinance: historical fetch failed for #{symbol} (#{response.code})")
        return []
      end

      result = response.parsed_response.dig("chart", "result", 0)
      return [] unless result

      timestamps = result["timestamp"] || []
      closes = result.dig("indicators", "quote", 0, "close") || []

      timestamps.zip(closes).filter_map do |ts, close|
        next if close.nil?
        { date: Time.at(ts).utc.to_date, close: close.to_f }
      end
    rescue => e
      Rails.logger.error("YahooFinance#fetch_historical #{symbol}: #{e.message}")
      []
    end

    # Daily closes (unadjusted) plus dividend events and the listing currency —
    # what a return split into price / dividends / currency needs.
    # => { currency: "USD", closes: { Date => Float }, dividends: { Date => Float } } or nil
    def fetch_history_with_events(symbol, from:, to: Time.current)
      response = self.class.get("#{CHART_URL}/#{symbol.gsub('^', '%5E')}", {
        query: { interval: "1d", period1: from.to_i, period2: to.to_i, events: "div" },
        headers: HEADERS,
        timeout: 15
      })
      return nil unless response.success?

      result = response.parsed_response.dig("chart", "result", 0)
      return nil unless result

      closes = (result["timestamp"] || []).zip(result.dig("indicators", "quote", 0, "close") || [])
                                         .each_with_object({}) do |(ts, close), h|
        h[Time.at(ts).utc.to_date] = close.to_f unless close.nil?
      end
      dividends = (result.dig("events", "dividends") || {}).values.each_with_object({}) do |d, h|
        h[Time.at(d["date"]).utc.to_date] = d["amount"].to_f
      end
      { currency: result.dig("meta", "currency"), closes: closes, dividends: dividends }
    rescue => e
      Rails.logger.error("YahooFinance#fetch_history_with_events #{symbol}: #{e.message}")
      nil
    end

    # Search Yahoo Finance for the best-matching ticker for a given base symbol.
    def search_ticker(base_ticker)
      response = self.class.get(SEARCH_URL, {
        query: { q: base_ticker, quotesCount: 10, newsCount: 0 },
        headers: HEADERS,
        timeout: 10
      })

      unless response.success?
        Rails.logger.warn("YahooFinance: search failed for #{base_ticker} (#{response.code})")
        return nil
      end

      quotes = response.parsed_response["quotes"] || []

      etf_matches = quotes.select do |q|
        q["typeDisp"]&.downcase == "etf" &&
          q["symbol"]&.split(".")&.first == base_ticker
      end

      return nil if etf_matches.empty?

      etf_matches.min_by do |q|
        suffix = q["symbol"].split(".")[1]
        EXCHANGE_PRIORITY[suffix] || 99
      end&.dig("symbol")
    rescue => e
      Rails.logger.error("YahooFinance#search_ticker #{base_ticker}: #{e.message}")
      nil
    end

    # Search by ISIN.
    def search_ticker_by_isin(isin)
      return nil if isin.blank?

      response = self.class.get(SEARCH_URL, {
        query: { q: isin, quotesCount: 10, newsCount: 0 },
        headers: HEADERS,
        timeout: 10
      })

      unless response.success?
        Rails.logger.warn("YahooFinance: ISIN search failed for #{isin} (#{response.code})")
        return nil
      end

      quotes = (response.parsed_response["quotes"] || [])
        .select { |q| q["typeDisp"]&.downcase == "etf" }

      return nil if quotes.empty?

      quotes.min_by do |q|
        suffix = q["symbol"].to_s.split(".")[1]
        EXCHANGE_PRIORITY[suffix] || 99
      end&.dig("symbol")
    rescue => e
      Rails.logger.error("YahooFinance#search_ticker_by_isin #{isin}: #{e.message}")
      nil
    end

    # Fetch sector for an equity via the search endpoint (no crumb required).
    # Returns { sector: "Information Technology" } mapped to iShares taxonomy, or nil.
    def fetch_asset_profile(yahoo_ticker)
      response = self.class.get(SEARCH_URL, {
        query: { q: yahoo_ticker, quotesCount: 5, newsCount: 0 },
        headers: HEADERS,
        timeout: 10
      })
      return nil unless response.success?

      quote = (response.parsed_response["quotes"] || [])
        .find { |q| q["symbol"] == yahoo_ticker }
      return nil unless quote

      raw_sector = quote["sector"].presence
      return nil unless raw_sector

      { sector: YAHOO_SECTOR_TO_ISHARES.fetch(raw_sector, raw_sector) }
    rescue => e
      Rails.logger.error("YahooFinance#fetch_asset_profile #{yahoo_ticker}: #{e.message}")
      nil
    end

    # Convert a normalized asset identifier back to a Yahoo Finance ticker.
    def self.resolve_ticker(identifier)
      return nil if identifier.blank?
      identifier.gsub("_", ".")
    end

    # Fetch top 10 ETF holdings via Yahoo Finance quoteSummary.
    # Returns [{ ticker:, name:, weight: }, ...] or nil on failure.
    def fetch_etf_top_holdings(yahoo_ticker)
      cookie, crumb = acquire_crumb
      return nil unless crumb

      response = self.class.get("https://query1.finance.yahoo.com/v10/finance/quoteSummary/#{yahoo_ticker}", {
        query: { modules: "topHoldings", crumb: crumb },
        headers: HEADERS.merge("Cookie" => cookie),
        timeout: 15
      })

      unless response.success?
        Rails.logger.warn("YahooFinance: topHoldings failed for #{yahoo_ticker} (#{response.code})")
        return nil
      end

      holdings = response.parsed_response.dig("quoteSummary", "result", 0, "topHoldings", "holdings") || []
      return nil if holdings.empty?

      holdings.map do |h|
        {
          ticker: h["symbol"],
          name:   h["holdingName"],
          weight: h.dig("holdingPercent", "raw")&.to_f
        }
      end
    rescue => e
      Rails.logger.error("YahooFinance#fetch_etf_top_holdings #{yahoo_ticker}: #{e.message}")
      nil
    end

    private

    def acquire_crumb
      plain_headers = { "User-Agent" => "Mozilla/5.0" }
      cookie_resp = self.class.get("https://fc.yahoo.com", { headers: plain_headers, follow_redirects: true, timeout: 10 })
      cookie = cookie_resp.headers["set-cookie"]&.split(";")&.first
      return [ nil, nil ] unless cookie

      crumb_resp = self.class.get("https://query1.finance.yahoo.com/v1/test/getcrumb", {
        headers: plain_headers.merge("Cookie" => cookie),
        timeout: 10
      })
      crumb = crumb_resp.body.presence
      return [ nil, nil ] unless crumb && !crumb.start_with?("{")

      [ cookie, crumb ]
    rescue => e
      Rails.logger.error("YahooFinance#acquire_crumb: #{e.message}")
      [ nil, nil ]
    end

    def fetch_single_quote(symbol)
      response = self.class.get("#{CHART_URL}/#{symbol.gsub('^', '%5E')}", {
        query: { range: "1d", interval: "1d" },
        headers: HEADERS,
        timeout: 10
      })

      unless response.success?
        Rails.logger.warn("YahooFinance: quote fetch failed for #{symbol} (#{response.code})")
        return nil
      end

      meta = response.parsed_response.dig("chart", "result", 0, "meta")
      return nil unless meta

      price      = meta["regularMarketPrice"]&.to_f
      prev_close = meta["chartPreviousClose"]&.to_f
      return nil unless price.present? && price > 0

      # Yahoo returns 'GBp' (pence) for London-listed securities — convert to GBP
      raw_currency = meta["currency"].to_s
      if raw_currency == "GBp"
        price      = price / 100.0
        prev_close = prev_close / 100.0 if prev_close
        currency   = "GBP"
      else
        currency = raw_currency.upcase.presence || "USD"
      end

      day_change_pct = (prev_close && prev_close > 0) ? (((price - prev_close) / prev_close) * 100).round(2) : nil

      { price: price, currency: currency.presence || "USD", day_change_pct: day_change_pct }
    rescue => e
      Rails.logger.error("YahooFinance#fetch_single_quote #{symbol}: #{e.message}")
      nil
    end
  end
end
