"""Identifier resolution: Aumora identifier -> Yahoo Finance ticker.

Resolution order:
  1. DB mapping table (asset_identifier_mappings) — populated by the name resolver.
     Covers European/international stocks like NOKIA→NOKIA.HE, ABBN→ABBN.SW.
  2. Pattern matching — fast path for clean US tickers (AAPL→AAPL) and
     already-suffixed identifiers (MTX_DE→MTX.DE).

Everything else (numeric local codes, bond/pool codes, non-equity types) returns
None. The valuation layer reports coverage so the gap is always honest.
"""

import re

_CLEAN_TICKER = re.compile(r"^[A-Z]{1,5}$")
_SUFFIXED = re.compile(r"^([A-Z]{1,6})_([A-Z]{1,3})$")


def resolve_yahoo_ticker(identifier: str, security_type: str | None = None) -> str | None:
    if not identifier:
        return None
    if not security_type or security_type.lower() != "equity":
        return None

    ident = identifier.strip().upper()

    # 1. DB mapping — covers resolved non-US names
    try:
        from ..db import identifier_mappings_repo as repo
        mapped = repo.get_yahoo_ticker(ident)
        if mapped:
            return mapped
    except Exception:
        pass  # DB unavailable — fall through to pattern matching

    # 2. Pattern matching — clean US tickers and exchange-suffixed identifiers
    if _CLEAN_TICKER.match(ident):
        return ident

    suffixed = _SUFFIXED.match(ident)
    if suffixed:
        # Core disambiguates same-ticker US listings as "<ticker>_US" (no Yahoo suffix).
        if suffixed.group(2) == "US":
            return suffixed.group(1)
        return f"{suffixed.group(1)}.{suffixed.group(2)}"

    return None
