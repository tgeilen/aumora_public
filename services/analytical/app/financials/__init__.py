"""Structured company financials (income, balance sheet, cash flow) for the agent.

Two sources behind one normalized shape (see `items.py`):
  - SEC EDGAR XBRL (`edgar.py`): official, 10+ years of annual filings for US
    filers and foreign SEC filers (20-F, IFRS). Enabled by SEC_USER_AGENT.
  - Yahoo via yfinance (`yahoo.py`): global, ~4 years annual + ~5 quarters.

`analysis.py` derives margins, growth and CAGRs — the engine computes, the AI
narrates. `service.py` picks the source.
"""
