class Asset < ApplicationRecord
  SYNC_PRICE_MAX_AGE = 1.day

  has_many :etf_holdings, dependent: :nullify
  has_many :etfs, through: :etf_holdings
  has_many :portfolio_asset_entries, dependent: :destroy
  has_many :portfolios, through: :portfolio_asset_entries

  validates :identifier, presence: true, uniqueness: true
  validates :name, presence: true

  scope :by_type,     ->(type)     { where(asset_type: type) }
  scope :by_country,  ->(country)  { where(country: country) }
  scope :by_industry, ->(industry) { where(industry: industry) }

  # Find or create an asset and keep its USD price up-to-date.
  # price_usd is the single canonical price field; conversion from a foreign
  # currency happens here at write time so readers never have to think about it.
  def self.find_or_create_by_normalized_identifier(details)
    identifier    = normalize_identifier(details[:asset_identifier])
    base_id       = extract_base_identifier(identifier)
    price_usd     = resolve_price_usd(details[:price], details[:currency])
    incoming_type = details[:asset_type]

    asset = match_security(identifier, base_id, details)

    if asset
      refresh_existing_asset(asset, price_usd, incoming_type, details)
      return asset
    end

    transaction do
      lock_id = Zlib.crc32(base_id) % 2_147_483_647
      connection.execute("SELECT pg_advisory_xact_lock(#{lock_id})")

      asset = match_security(identifier, base_id, details)

      if asset
        refresh_existing_asset(asset, price_usd, incoming_type, details)
        return asset
      end

      # The ticker is taken by a different security: give this one its own row,
      # suffixed with its home exchange (ENR -> ENR_DE, priced as ENR.DE).
      if find_existing(identifier, base_id)
        identifier, yahoo = disambiguated_identifier(identifier, details[:isin])
        return find_by(identifier: identifier) if exists?(identifier: identifier)
      end

      create!(
        identifier:  identifier,
        name:        details[:asset_name],
        asset_type:  incoming_type,
        industry:    details[:industry],
        country:     details[:country],
        isin:        equity_isin(details),
        yahoo_ticker: yahoo,
        price_usd:   price_usd,
        price_usd_at: price_usd.present? ? Time.current : nil
      )
    end
  end

  # ISIN prefix -> Yahoo exchange suffix for the disambiguated identifier.
  # Identifiers use the suffix code (ENR_DE, SU_PA) so the analytical
  # resolver's "<base>_<suffix>" pattern maps them to a real Yahoo symbol.
  ISIN_EXCHANGE = {
    "US" => "", "DE" => "DE", "FR" => "PA", "NL" => "AS", "CH" => "SW", "GB" => "L", "IT" => "MI",
    "ES" => "MC", "SE" => "ST", "DK" => "CO", "NO" => "OL", "FI" => "HE", "BE" => "BR", "AT" => "VI",
    "PT" => "LS", "JP" => "T", "HK" => "HK", "AU" => "AX", "CA" => "TO"
  }.freeze

  # Provider country labels (German + English) -> one key, for "same security?" checks.
  COUNTRY_ALIASES = {
    "vereinigte staaten" => "us", "vereinigte staaten von amerika" => "us", "united states" => "us",
    "usa" => "us", "us" => "us", "deutschland" => "de", "germany" => "de", "frankreich" => "fr",
    "france" => "fr", "vereinigtes königreich" => "gb", "united kingdom" => "gb", "großbritannien" => "gb",
    "niederlande" => "nl", "netherlands" => "nl", "schweiz" => "ch", "switzerland" => "ch",
    "italien" => "it", "italy" => "it", "spanien" => "es", "spain" => "es", "japan" => "jp",
    "kanada" => "ca", "canada" => "ca", "schweden" => "se", "sweden" => "se", "dänemark" => "dk",
    "denmark" => "dk", "belgien" => "be", "belgium" => "be", "österreich" => "at", "austria" => "at",
    "irland" => "ie", "ireland" => "ie", "finnland" => "fi", "finland" => "fi", "norwegen" => "no",
    "norway" => "no", "portugal" => "pt", "australien" => "au", "australia" => "au",
    "hongkong" => "hk", "hong kong" => "hk", "china" => "cn", "taiwan" => "tw", "indien" => "in",
    "india" => "in", "südkorea" => "kr", "korea" => "kr", "south korea" => "kr", "brasilien" => "br",
    "brazil" => "br", "israel" => "il", "singapur" => "sg", "singapore" => "sg", "mexiko" => "mx",
    "mexico" => "mx", "südafrika" => "za", "south africa" => "za", "luxemburg" => "lu", "luxembourg" => "lu"
  }.freeze

  # The existing row for this ticker, unless it is demonstrably a different
  # security (different equity ISIN, or a different country before ISINs were
  # stored). Bonds keep issuer-level matching: one issuer, many ISINs.
  def self.match_security(identifier, base_id, details)
    isin = equity_isin(details)
    if isin
      by_isin = find_by(isin: isin)
      return by_isin if by_isin
    end

    candidate = find_existing(identifier, base_id)
    return candidate if candidate.nil? || isin.nil?
    return nil if candidate.isin.present? && candidate.isin != isin
    return nil if candidate.isin.blank? && different_country?(candidate.country, details[:country])

    candidate
  end
  private_class_method :match_security

  def self.equity_isin(details)
    details[:asset_type] == "equity" ? details[:isin].presence : nil
  end
  private_class_method :equity_isin

  # Only labels we recognise count: an unmapped spelling must not split one
  # company into two assets.
  def self.different_country?(a, b)
    ka = COUNTRY_ALIASES[a.to_s.strip.downcase]
    kb = COUNTRY_ALIASES[b.to_s.strip.downcase]
    ka.present? && kb.present? && ka != kb
  end
  private_class_method :different_country?

  def self.disambiguated_identifier(identifier, isin)
    prefix = isin.to_s[0, 2]
    suffix = ISIN_EXCHANGE.fetch(prefix, prefix.presence || "X")
    base = identifier.to_s.split("_").first
    yahoo = if suffix == "" then base
    elsif ISIN_EXCHANGE.key?(prefix) then "#{base}.#{suffix}"
    end
    [ "#{base}_#{suffix.presence || 'US'}", yahoo ]
  end
  private_class_method :disambiguated_identifier

  # Exact match only, then the un-suffixed base ("FOO_2" -> "FOO"). This used
  # to be `identifier LIKE '%base%'`, which linked any new ticker to the first
  # existing identifier containing it: Simon Property (SPG) became Spain's
  # government bonds (SPGB), and so on.
  def self.find_existing(identifier, base_id)
    find_by(identifier: identifier) ||
      (base_id.present? && base_id != identifier ? find_by(identifier: base_id) : nil)
  end
  private_class_method :find_existing

  # Refresh price on an existing asset and correct a stale classification.
  # "Equity wins" conflicts: an issuer's stock and its bonds share one identifier
  # row in this model, and the stock is what users hold — so an equity-classed
  # holding must never leave the row labelled 'bond'. A blank type is filled from
  # whatever class arrives. (Asset misclassification fix.)
  def self.refresh_existing_asset(asset, price_usd, incoming_type, details = {})
    updates = {}
    # First ISIN-carrying sync of a matching equity claims the row.
    isin = equity_isin(details)
    updates[:isin] = isin if isin && asset.isin.blank?
    # A holdings file's price is last night's close at best; it only fills in
    # for instruments no live quote has touched in the last day.
    if price_usd.present? && (asset.price_usd.nil? || asset.price_usd_at.nil? || asset.price_usd_at < SYNC_PRICE_MAX_AGE.ago)
      updates[:price_usd]    = price_usd
      updates[:price_usd_at] = Time.current
    end
    if incoming_type == "equity" && asset.asset_type != "equity"
      updates[:asset_type] = "equity"
    elsif asset.asset_type.blank? && incoming_type.present?
      updates[:asset_type] = incoming_type
    end
    asset.update_columns(updates) if updates.any?
  end

  # True when the stored price was written within the last 30 minutes
  # (i.e. it came from a live Yahoo Finance refresh, not a daily import).
  def live_price_fresh?
    price_usd_at.present? && price_usd_at >= 30.minutes.ago
  end

  def self.normalize_identifier(identifier)
    return nil unless identifier.present?

    id = identifier.to_s.strip.upcase
    id = id.gsub(/^(NYSE:|NASDAQ:|NYSEARCA:|BATS:|TSE:|LSE:)/, "")
    id = id.gsub(/[.:,\/\\]/, "_")
    return id if id =~ /^[A-Z0-9]{12}$/

    id.gsub(/[^A-Z0-9_]/, "")
  end

  def self.extract_base_identifier(identifier)
    return nil unless identifier.present?

    base = identifier.split(/[_.:,\/\\]/).first
    base.present? && base.length >= 2 ? base : identifier
  end

  def self.find_overlapping_assets(min_etfs = 2)
    joins(:etf_holdings)
      .select("assets.*, COUNT(DISTINCT etf_holdings.etf_id) as etf_count")
      .group("assets.id")
      .having("COUNT(DISTINCT etf_holdings.etf_id) >= ?", min_etfs)
      .order("etf_count DESC")
  end

  def etf_weights(as_of_date = nil)
    query = etf_holdings.includes(:etf)
    query = query.where(as_of_date: as_of_date) if as_of_date

    unless as_of_date
      latest_holdings = {}
      etf_holdings.order(as_of_date: :desc).each do |holding|
        latest_holdings[holding.etf_id] ||= holding
      end
      return latest_holdings.values.map do |holding|
        { etf_id: holding.etf_id, ticker: holding.etf.ticker,
          name: holding.etf.name, weight: holding.weight,
          as_of_date: holding.as_of_date }
      end
    end

    query.map do |holding|
      { etf_id: holding.etf_id, ticker: holding.etf.ticker,
        name: holding.etf.name, weight: holding.weight,
        as_of_date: holding.as_of_date }
    end
  end

  private

  def self.resolve_price_usd(price, currency)
    return nil if price.blank?
    return price.to_f if currency.blank? || currency.upcase == "USD"

    converted = ExchangeRate.convert_to_usd(price.to_f, currency)
    if converted.nil?
      Rails.logger.warn("Asset: no exchange rate for #{currency}, price not stored")
    end
    converted
  end
end
