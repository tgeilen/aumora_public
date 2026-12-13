class OpenFigiService
  include HTTParty

  BASE_URL = "https://api.openfigi.com/v3/mapping"

  # Bloomberg exchCode → Yahoo Finance suffix (nil = no suffix, i.e. US)
  EXCH_TO_YAHOO_SUFFIX = {
    "GY" => ".DE",
    "LN" => ".L",
    "NA" => ".AS",
    "FP" => ".PA",
    "IM" => ".MI",
    "SW" => ".SW",
    "GR" => ".F",
    "AV" => ".VI",
    "SM" => ".MC",
    "BB" => ".BR",
    "PW" => ".WA",
    "CP" => ".CO",
    "SS" => ".ST",
    "HO" => ".HE",
    "NO" => ".OL"
  }.freeze

  # Lower number = preferred
  EXCHANGE_PRIORITY = {
    "US" => 1, "UW" => 1, "UN" => 1, "UA" => 1,
    "GY" => 2,
    "LN" => 3,
    "NA" => 4,
    "FP" => 5,
    "IM" => 6,
    "SW" => 7,
    "GR" => 8
  }.freeze

  def self.lookup(isin)
    new.lookup(isin)
  end

  def lookup(isin)
    response = HTTParty.post(
      BASE_URL,
      body: [ { idType: "ID_ISIN", idValue: isin } ].to_json,
      headers: build_headers,
      timeout: 10
    )

    unless response.success?
      Rails.logger.warn("[OpenFIGI] lookup failed for #{isin}: HTTP #{response.code}")
      return nil
    end

    data = response.parsed_response&.dig(0, "data")
    return nil if data.blank?

    relevant = data.select { |r| relevant_security?(r) }
    return nil if relevant.empty?

    best = relevant.min_by { |r| EXCHANGE_PRIORITY[r["exchCode"]] || 99 }

    ticker  = best["ticker"]
    suffix  = EXCH_TO_YAHOO_SUFFIX[best["exchCode"]]
    yahoo   = suffix ? "#{ticker}#{suffix}" : ticker

    {
      ticker:        ticker,
      name:          best["name"].to_s.titleize,
      security_type: normalize_security_type(best["securityType"]),
      exch_code:     best["exchCode"],
      yahoo_ticker:  yahoo
    }
  rescue => e
    Rails.logger.error("[OpenFIGI] lookup error for #{isin}: #{e.message}")
    nil
  end

  private

  def build_headers
    headers = { "Content-Type" => "application/json" }
    api_key = ENV["OPENFIGI_API_KEY"]
    headers["X-OPENFIGI-APIKEY"] = api_key if api_key.present?
    headers
  end

  def relevant_security?(record)
    type   = record["securityType"]&.downcase || ""
    sector = record["marketSector"]&.downcase || ""
    return false if sector == "index" || type.include?("option") || type.include?("future") || type.include?("warrant")
    sector == "equity" || type.include?("etp") || type.include?("etf")
  end

  def normalize_security_type(type)
    t = type&.downcase || ""
    return "etf"    if t.include?("etp") || t.include?("etf")
    return "bond"   if t.include?("bond") || t.include?("note")
    "equity"
  end
end
