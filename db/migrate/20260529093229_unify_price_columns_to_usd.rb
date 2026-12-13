class UnifyPriceColumnsToUsd < ActiveRecord::Migration[8.0]
  def up
    # ── Assets ──────────────────────────────────────────────────────────────
    # Consolidate: prefer live_price_usd (fresher), fall back to price_usd.
    execute <<~SQL
      UPDATE assets
      SET
        price_usd            = COALESCE(live_price_usd, price_usd),
        price_usd_as_of_date = GREATEST(live_price_usd_at, price_usd_as_of_date)
      WHERE live_price_usd IS NOT NULL
    SQL

    rename_column :assets, :price_usd_as_of_date, :price_usd_at

    remove_column :assets, :price,             :decimal
    remove_column :assets, :price_currency,    :string
    remove_column :assets, :price_as_of_date,  :datetime
    remove_column :assets, :live_price_usd,    :decimal
    remove_column :assets, :live_price_usd_at, :datetime

    # ── ETFs ────────────────────────────────────────────────────────────────
    # live_price is USD-converted by jobs; current_price may be in etf.currency.
    # Prefer live_price as the consolidated value.
    add_column :etfs, :price_usd,    :decimal, precision: 15, scale: 6
    add_column :etfs, :price_usd_at, :datetime

    execute <<~SQL
      UPDATE etfs
      SET
        price_usd    = COALESCE(live_price, current_price),
        price_usd_at = COALESCE(live_price_at, last_updated_at)
    SQL

    remove_column :etfs, :current_price, :decimal
    remove_column :etfs, :live_price,    :decimal
    remove_column :etfs, :live_price_at, :datetime
    # etfs.currency kept — records the ETF's denomination currency (display / history).

    # NOTE: ETFs that never had a Yahoo Finance price refresh (live_price was NULL)
    # will have price_usd set from current_price, which iShares stored in the ETF's
    # local currency (EUR, GBP, etc.) rather than USD. Run PriceRefreshJob immediately
    # after this migration on production to overwrite those with correct USD values:
    #   bin/rails runner "PriceRefreshJob.perform_now"
  end

  def down
    # ── ETFs ────────────────────────────────────────────────────────────────
    add_column :etfs, :current_price, :decimal, precision: 15, scale: 6
    add_column :etfs, :live_price,    :decimal, precision: 15, scale: 6
    add_column :etfs, :live_price_at, :datetime

    execute "UPDATE etfs SET live_price = price_usd, live_price_at = price_usd_at"

    remove_column :etfs, :price_usd,    :decimal
    remove_column :etfs, :price_usd_at, :datetime

    # ── Assets ──────────────────────────────────────────────────────────────
    rename_column :assets, :price_usd_at, :price_usd_as_of_date

    add_column :assets, :price,             :decimal,  precision: 15, scale: 6
    add_column :assets, :price_currency,    :string
    add_column :assets, :price_as_of_date,  :datetime
    add_column :assets, :live_price_usd,    :decimal,  precision: 15, scale: 6
    add_column :assets, :live_price_usd_at, :datetime

    execute "UPDATE assets SET live_price_usd = price_usd, live_price_usd_at = price_usd_at"
  end
end
