require "test_helper"

class EtfTest < ActiveSupport::TestCase
  setup do
    @provider = EtfProvider.find_or_create_by!(name: "iShares")
    @etf = Etf.create!(ticker: "TESTBD", name: "Test Corp Bond UCITS ETF", provider: @provider, metadata: { isin: "X" })
    @date = Date.new(2026, 11, 17)
  end

  def row(ticker, weight, name: "#{ticker} CORP", asset_class: "bond")
    { ticker: ticker, name: name, weight: weight, identifier: ticker, asset_class: asset_class, as_of_date: @date }
  end

  test "aggregate sums rows sharing a ticker and keeps the first row's details" do
    rows = Etf.aggregate_holdings_by_identifier([
      row("STLA", 0.0046, name: "STELLANTIS NV 5.25%"),
      row("CRWV", 0.0040),
      row("STLA", 0.0037, name: "STELLANTIS NV 3.1%")
    ])

    assert_equal %w[STLA CRWV], rows.map { |r| r[:identifier] }
    stla = rows.first
    assert_in_delta 0.0083, stla[:weight], 1e-12
    assert_equal "STELLANTIS NV 5.25%", stla[:name]
  end

  test "aggregate makes the asset equity if any of its rows is equity" do
    rows = Etf.aggregate_holdings_by_identifier([ row("BAC", 0.01), row("BAC", 0.02, asset_class: "equity") ])
    assert_equal "equity", rows.sole[:asset_class]
  end

  test "aggregate falls back to the name when the ticker is unusable" do
    rows = Etf.aggregate_holdings_by_identifier([
      row("-", 0.01, name: "EUR Cash"), row("-", 0.02, name: "USD Cash"), row("-", 0.03, name: "EUR Cash")
    ])
    assert_equal 2, rows.size
    assert_in_delta 0.04, rows.find { |r| r[:name] == "EUR Cash" }[:weight], 1e-12
  end

  test "update_holdings_from_data keeps the full weight of repeated issuers" do
    @etf.update_holdings_from_data([
      row("STLA", 0.30), row("CRWV", 0.25), row("STLA", 0.20), row("STLA", 0.15), row("CRWV", 0.10)
    ], @date)

    holdings = @etf.holdings.where(as_of_date: @date).includes(:asset)
    assert_equal 2, holdings.size
    assert_in_delta 1.0, holdings.sum(&:weight).to_f, 1e-9
    assert_in_delta 0.65, holdings.find { |h| h.asset.identifier == "STLA" }.weight.to_f, 1e-9
  end

  test "real bond fund fixture imports at full weight" do
    csv = EtfData::Fetchers::IsharesFetcher.holdings_json_to_csv(file_fixture("ishares/holdings_bond.json").read)
    file = Tempfile.new([ "bond", ".csv" ]).tap { |f| f.write(csv); f.close }
    parser = EtfData::Parsers::IsharesBondParser.new
    data = parser.parse(file.path)

    @etf.update_holdings_from_data(data, parser.as_of_date)

    holdings = @etf.holdings.where(as_of_date: parser.as_of_date)
    assert_equal 3, holdings.count # ICSEALD, STLA (x2), CRWV
    assert_in_delta data.sum { |h| h[:weight] }, holdings.sum(:weight).to_f, 1e-6
  ensure
    file&.unlink
  end

  test "aggregate keeps same-ticker equities with different ISINs apart" do
    rows = Etf.aggregate_holdings_by_identifier([
      row("ENR", 0.02, name: "SIEMENS ENERGY N AG", asset_class: "equity").merge(isin: "DE000ENER6Y0"),
      row("ENR", 0.001, name: "ENERGIZER HOLDINGS", asset_class: "equity").merge(isin: "US29272W1099"),
      row("ENR", 0.003, name: "SIEMENS ENERGY N AG", asset_class: "equity").merge(isin: "DE000ENER6Y0")
    ])
    assert_equal [ [ "ENR", 0.023 ], [ "ENR", 0.001 ] ], rows.map { |r| [ r[:identifier], r[:weight].round(6) ] }
  end
end
