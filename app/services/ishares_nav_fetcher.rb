require "nokogiri"

class IsharesNavFetcher
  NAV_AJAX_ID = "1535604580385".freeze
  BASE_URL    = "https://www.ishares.com".freeze

  GERMAN_MONTHS = {
    "jan" => 1, "feb" => 2, "mär" => 3, "mar" => 3,
    "apr" => 4, "mai" => 5, "jun" => 6,
    "jul" => 7, "aug" => 8, "sep" => 9,
    "okt" => 10, "nov" => 11, "dez" => 12
  }.freeze

  HEADERS = {
    "User-Agent"      => "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36",
    "Accept"          => "*/*",
    "Accept-Language" => "de-DE,de;q=0.9"
  }.freeze

  # Returns [{ date: Date, nav: Float, currency: String }, ...] sorted ascending.
  # Returns [] on failure.
  def fetch(etf)
    product_id = extract_product_id(etf.specific_url)
    return [] unless product_id

    url = "#{BASE_URL}/de/privatanleger/de/produkte/#{product_id}/fund/#{NAV_AJAX_ID}.ajax" \
          "?fileType=xls&fileName=#{etf.ticker}_fund&dataType=fund"

    response = HTTParty.get(url, headers: HEADERS.merge("Referer" => etf.specific_url), timeout: 30)

    unless response.success?
      Rails.logger.warn("[IsharesNavFetcher] HTTP #{response.code} for ETF #{etf.ticker}")
      return []
    end

    parse_nav_xls(response.body.to_s)
  rescue => e
    Rails.logger.error("[IsharesNavFetcher] #{etf.ticker}: #{e.message}")
    []
  end

  # Upsert NAV history for an ETF into etf_price_histories.
  # Returns count of inserted/updated rows.
  def sync(etf)
    rows = fetch(etf)
    return 0 if rows.empty?

    now = Time.current
    records = rows.uniq { |r| r[:date] }.map do |r|
      { etf_id: etf.id, date: r[:date], nav: r[:nav], currency: r[:currency],
        created_at: now, updated_at: now }
    end

    EtfPriceHistory.upsert_all(
      records,
      unique_by: [ :etf_id, :date ],
      update_only: [ :nav, :currency, :updated_at ],
      record_timestamps: false
    )

    rows.size
  end

  private

  def extract_product_id(url)
    return nil if url.blank?
    url.match(/\/produkte\/(\d+)/)&.captures&.first
  end

  NS = { "ss" => "urn:schemas-microsoft-com:office:spreadsheet" }.freeze

  def parse_nav_xls(xml_body)
    clean = xml_body.to_s.encode("UTF-8", invalid: :replace, undef: :replace).sub(/\A(\xEF\xBB\xBF)+/, "")
    doc   = Nokogiri::XML(clean) { |c| c.recover }
    rows  = []
    in_data = false

    doc.xpath("//ss:Row", NS).each do |row|
      cells = row.xpath(".//ss:Data", NS)
      next if cells.empty?

      values = cells.map(&:text)

      # Header row detection
      if values.include?("NAV")
        in_data = true
        next
      end

      next unless in_data

      date = parse_german_date(values[0])
      next unless date

      currency = values[1].to_s.strip.first(10).presence
      nav      = values[2].to_s.strip
      next if nav.empty?

      nav_f = nav.gsub(",", ".").to_f
      next if nav_f <= 0

      rows << { date: date, nav: nav_f, currency: currency }
    end

    rows.sort_by { |r| r[:date] }
  end

  def parse_german_date(str)
    return nil if str.blank?
    # Formats: "26.Mai2026", "30.Apr.2026", "31.März2026", "28.Juni2022"
    m = str.match(/\A(\d{1,2})\.([A-Za-zäöüÄÖÜß\.]+?)(\d{4})\z/)
    return nil unless m

    day        = m[1].to_i
    month_raw  = m[2].gsub(".", "").downcase.strip
    year       = m[3].to_i
    month_key  = month_raw[0..2]
    month      = GERMAN_MONTHS[month_key]

    return nil unless month && day.between?(1, 31) && year > 2000

    Date.new(year, month, day)
  rescue ArgumentError
    nil
  end
end
