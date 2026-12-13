require "test_helper"

# Fixtures are trimmed copies of real responses from the iShares holdings API
# (get-product-data, component=holdings.all), captured 2026-11-18.
class IsharesFetcherTest < ActiveSupport::TestCase
  Fetcher = EtfData::Fetchers::IsharesFetcher

  FakeResponse = Struct.new(:body, :code) do
    def success? = code == 200
  end

  def fixture_json(name) = file_fixture("ishares/#{name}").read

  def parsed_rows(csv)
    CSV.parse(csv)
  end

  test "extracts the portfolio id from product URLs, including the double-slash variant" do
    assert_equal "251801", Fetcher.portfolio_id_from_url(
      "https://www.ishares.com/de/privatanleger/de/produkte/251801/ishares-developed-markets-property-yield-ucits-etf?siteEntryPassthrough=true")
    assert_equal "332475", Fetcher.portfolio_id_from_url(
      "https://www.ishares.com/de/privatanleger/de/produkte//332475/?siteEntryPassthrough=true")
    assert_nil Fetcher.portfolio_id_from_url(nil)
    assert_nil Fetcher.portfolio_id_from_url("https://www.ishares.com/de/privatanleger/de")
  end

  test "renders the API JSON in the legacy German CSV layout" do
    rows = parsed_rows(Fetcher.holdings_json_to_csv(fixture_json("holdings_equity.json")))

    assert_equal [ "Fondsposition per", "2026-11-17" ], rows[0]
    header = rows[2]
    %w[Emittententicker Name Sektor Anlageklasse Standort Kurs Marktwährung].each { |h| assert_includes header, h }
    assert_includes header, "Gewichtung (%)"

    apple = rows[3]
    assert_equal "AAPL", apple[header.index("Emittententicker")]
    assert_equal "18,81993", apple[header.index("Gewichtung (%)")] # full precision, German decimal
    assert_equal "Vereinigte Staaten", apple[header.index("Standort")]
    assert_equal 4 + 3, rows.size
  end

  test "returns nil for a response without a holdings table" do
    assert_nil Fetcher.holdings_json_to_csv({ "componentsByNameMap" => {} }.to_json)
    assert_nil Fetcher.holdings_json_to_csv("<html>not json</html>")
  end

  test "equity parser reads the converted CSV" do
    parse_with(EtfData::Parsers::IsharesEquityParser.new, "holdings_equity.json") => [parser, holdings]

    assert_equal Date.new(2026, 11, 17), parser.as_of_date
    apple = holdings.find { |h| h[:ticker] == "AAPL" }
    assert_in_delta 0.1881993, apple[:weight], 1e-9
    assert_equal "equity", apple[:asset_class]
    assert_equal "USD", apple[:currency]
    assert_in_delta 351.91, apple[:price], 1e-6
  end

  test "bond parser reads the converted CSV" do
    parse_with(EtfData::Parsers::IsharesBondParser.new, "holdings_bond.json") => [parser, holdings]

    assert_equal Date.new(2026, 11, 17), parser.as_of_date
    assert holdings.any? { |h| h[:ticker] == "STLA" }
    assert holdings.all? { |h| h[:weight].to_f.positive? }
  end

  test "fetch_etf_holdings pulls from the API and stores holdings" do
    provider = EtfProvider.find_or_create_by!(name: "iShares")
    etf = Etf.create!(ticker: "TESTIT", name: "iShares MSCI World Information Technology Sector Advanced UCITS ETF",
                      provider: provider, metadata: { isin: "IE000TEST001" },
                      specific_url: "https://www.ishares.com/de/privatanleger/de/produkte/308858/x?siteEntryPassthrough=true")

    requested = nil
    fake_get = ->(url, **) { requested = url; FakeResponse.new(fixture_json("holdings_equity.json"), 200) }
    no_limit = ->(*, &blk) { [ true, blk.call ] }

    holdings = EtfData::RateLimiter.stub(:with_rate_limiting, no_limit) do
      HTTParty.stub(:get, fake_get) { Fetcher.new(provider).fetch_etf_holdings(etf) }
    end

    assert_match(/portfolioId=308858/, requested)
    assert_match(/component=holdings.all/, requested)
    assert_equal 4, holdings.size
    assert_equal 4, etf.reload.holdings.where(as_of_date: Date.new(2026, 11, 17)).count
  end

  test "fetch_etf_holdings flags HTTP 429 as rate limited" do
    provider = EtfProvider.find_or_create_by!(name: "iShares")
    etf = Etf.new(ticker: "TESTRL", specific_url: "https://www.ishares.com/de/privatanleger/de/produkte/308858/")
    fetcher = Fetcher.new(provider)

    EtfData::RateLimiter.stub(:with_rate_limiting, ->(*, &blk) { [ true, blk.call ] }) do
      HTTParty.stub(:get, FakeResponse.new("Too Many Requests", 429)) do
        assert_nil fetcher.fetch_etf_holdings(etf)
      end
    end
    assert fetcher.rate_limited?
  end

  test "summary-row filter keeps holdings whose names merely contain a summary word" do
    parser = EtfData::Parsers::IsharesEquityParser.new
    refute parser.send(:is_sector_summary, "TTE", "TOTALENERGIES")
    refute parser.send(:is_sector_summary, "TTE", "TOTAL SA")
    refute parser.send(:is_sector_summary, "G1A", "GESAMTMETALL AG")
    assert parser.send(:is_sector_summary, "-", "Total")
    assert parser.send(:is_sector_summary, "-", "Sektor Zwischensumme:")
    assert parser.send(:is_sector_summary, "", "TOTALENERGIES")
  end

  private

  def parse_with(parser, fixture)
    file = Tempfile.new([ "holdings", ".csv" ])
    file.write(Fetcher.holdings_json_to_csv(fixture_json(fixture)))
    file.close
    [ parser, parser.parse(file.path) ]
  ensure
    file&.unlink
  end
end
