from app.enrichment.resolver import resolve_yahoo_ticker


def test_clean_ticker_assumed_us():
    assert resolve_yahoo_ticker("AAPL", "equity") == "AAPL"


def test_exchange_suffixed_converts_underscore_to_dot():
    assert resolve_yahoo_ticker("MTX_DE", "equity") == "MTX.DE"


def test_numeric_local_code_is_unresolved():
    assert resolve_yahoo_ticker("1378", "equity") is None


def test_bond_pool_code_is_unresolved():
    assert resolve_yahoo_ticker("G2MA8946", "equity") is None


def test_non_equity_is_skipped():
    assert resolve_yahoo_ticker("AAPL", "bond") is None


def test_missing_security_type_is_skipped():
    # None security_type is treated as non-equity — resolver requires explicit "equity"
    assert resolve_yahoo_ticker("AAPL", None) is None


def test_us_disambiguated_identifier_maps_to_plain_ticker():
    assert resolve_yahoo_ticker("ENR_US", "equity") == "ENR"
    assert resolve_yahoo_ticker("ENR_DE", "equity") == "ENR.DE"
