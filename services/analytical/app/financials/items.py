"""The normalized line items every financials source maps onto.

Sign convention: outflows (capex, dividends, buybacks) are reported as POSITIVE
amounts, whatever the source's sign, so `free_cash_flow = ocf - capex` holds.
"""

FLOW_ITEMS = (
    "revenue",
    "gross_profit",
    "operating_income",
    "net_income",
    "ebitda",
    "research_development",
    "diluted_eps",
    "diluted_shares",
    "operating_cash_flow",
    "capex",
    "free_cash_flow",
    "dividends_paid",
    "share_buybacks",
)

BALANCE_ITEMS = (
    "total_assets",
    "total_liabilities",
    "total_equity",
    "cash",
    "total_debt",
)

ALL_ITEMS = FLOW_ITEMS + BALANCE_ITEMS
OUTFLOW_ITEMS = {"capex", "dividends_paid", "share_buybacks"}


def finalize_period(row: dict) -> dict:
    """Fill free cash flow when a source reports its parts but not the total, and
    normalize outflow signs."""
    for key in OUTFLOW_ITEMS:
        if row.get(key) is not None:
            row[key] = abs(row[key])
    if (
        row.get("free_cash_flow") is None
        and row.get("operating_cash_flow") is not None
        and row.get("capex") is not None
    ):
        row["free_cash_flow"] = row["operating_cash_flow"] - row["capex"]
    return row
