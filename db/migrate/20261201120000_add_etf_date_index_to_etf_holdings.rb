# The look-through reads "latest holdings per ETF" (MAX(as_of_date) per etf_id,
# then etf_id + as_of_date). The unique (etf_id, asset_id, as_of_date) index
# can't serve the date filter; (etf_id, as_of_date) can, and it also covers
# every lookup the single-column etf_id index served, so that one goes.
class AddEtfDateIndexToEtfHoldings < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def change
    add_index :etf_holdings, %i[etf_id as_of_date], algorithm: :concurrently,
              name: "index_etf_holdings_on_etf_id_and_as_of_date", if_not_exists: true
    remove_index :etf_holdings, :etf_id, algorithm: :concurrently,
                 name: "index_etf_holdings_on_etf_id", if_exists: true
  end
end
