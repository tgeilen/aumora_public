require "test_helper"

class AssetTest < ActiveSupport::TestCase
  # Asset misclassification fix: an existing asset's type must be correctable so a
  # stock first ingested (wrongly) as `bond` flips to `equity` when an equity
  # holding references it. "Equity wins" conflicts; bonds never downgrade equities.

  test "upgrades an existing bond to equity when an equity holding arrives" do
    Asset.create!(identifier: "AAPL", name: "APPLE INC", asset_type: "bond", industry: "Technologie")
    Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "AAPL", asset_name: "Apple Inc", asset_type: "equity"
    )
    assert_equal "equity", Asset.find_by(identifier: "AAPL").asset_type
  end

  test "does not downgrade an equity to bond when a bond holding arrives" do
    Asset.create!(identifier: "AAPL", name: "APPLE INC", asset_type: "equity")
    Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "AAPL", asset_name: "Apple Inc", asset_type: "bond"
    )
    assert_equal "equity", Asset.find_by(identifier: "AAPL").asset_type
  end

  test "fills a blank asset_type from the incoming class" do
    Asset.create!(identifier: "XYZ", name: "Some Co", asset_type: nil)
    Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "XYZ", asset_name: "Some Co", asset_type: "bond"
    )
    assert_equal "bond", Asset.find_by(identifier: "XYZ").asset_type
  end

  test "creates a new asset with the incoming type" do
    Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "NEWCO", asset_name: "New Co", asset_type: "equity"
    )
    assert_equal "equity", Asset.find_by(identifier: "NEWCO").asset_type
  end

  test "a new ticker is not linked to an existing identifier that merely contains it" do
    spain = Asset.create!(identifier: "SPGB", name: "SPAIN (KINGDOM OF)", asset_type: "bond")
    simon = Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "SPG", asset_name: "SIMON PROPERTY GROUP REIT INC", asset_type: "equity"
    )
    refute_equal spain.id, simon.id
    assert_equal "SPG", simon.identifier
    assert_equal "bond", spain.reload.asset_type
  end

  test "a suffixed identifier resolves to its exact base asset" do
    base = Asset.create!(identifier: "STLA", name: "STELLANTIS NV", asset_type: "bond")
    found = Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "STLA_2", asset_name: "STELLANTIS NV", asset_type: "bond"
    )
    assert_equal base.id, found.id
  end

  # Same ticker, different security (ENR = Siemens Energy on Xetra and Energizer on NYSE).
  def enr(isin, country, name)
    Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "ENR", asset_name: name, asset_type: "equity", country: country, isin: isin
    )
  end

  test "an equity with a different ISIN gets its own exchange-suffixed asset" do
    energizer = enr("US29272W1099", "Vereinigte Staaten", "ENERGIZER HOLDINGS")
    siemens = enr("DE000ENER6Y0", "Deutschland", "SIEMENS ENERGY N AG")

    refute_equal energizer.id, siemens.id
    assert_equal [ "ENR", "US29272W1099" ], [ energizer.identifier, energizer.isin ]
    assert_equal [ "ENR_DE", "ENR.DE", "DE000ENER6Y0" ], [ siemens.identifier, siemens.yahoo_ticker, siemens.isin ]
    # Later syncs find each security again by ISIN.
    assert_equal siemens.id, enr("DE000ENER6Y0", "Deutschland", "SIEMENS ENERGY N AG").id
    assert_equal energizer.id, enr("US29272W1099", "Vereinigte Staaten", "ENERGIZER HOLDINGS").id
  end

  test "a legacy row without ISIN is claimed by the same-country security only" do
    legacy = Asset.create!(identifier: "ENR", name: "ENERGIZER HOLDINGS", asset_type: "equity",
                           country: "Vereinigte Staaten")
    siemens = enr("DE000ENER6Y0", "Germany", "SIEMENS ENERGY N AG")
    energizer = enr("US29272W1099", "United States", "ENERGIZER HOLDINGS")

    assert_equal "ENR_DE", siemens.identifier
    assert_equal legacy.id, energizer.id
    assert_equal "US29272W1099", legacy.reload.isin
  end

  test "a US security displaced by a foreign one is suffixed _US with a plain Yahoo ticker" do
    enr("DE000ENER6Y0", "Deutschland", "SIEMENS ENERGY N AG")
    energizer = enr("US29272W1099", "Vereinigte Staaten", "ENERGIZER HOLDINGS")
    assert_equal [ "ENR_US", "ENR" ], [ energizer.identifier, energizer.yahoo_ticker ]
  end

  test "bonds of one issuer still share the issuer asset despite different ISINs" do
    first = Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "STLA", asset_name: "STELLANTIS NV", asset_type: "bond", isin: "XS0000000001"
    )
    second = Asset.find_or_create_by_normalized_identifier(
      asset_identifier: "STLA", asset_name: "STELLANTIS NV", asset_type: "bond", isin: "XS0000000002"
    )
    assert_equal first.id, second.id
  end
end
