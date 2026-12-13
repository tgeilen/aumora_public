"""Name-based identifier resolution via Yahoo Finance Search.

For assets whose identifier doesn't cleanly map to a Yahoo ticker (e.g. European
stocks that need an exchange suffix like NOKIA→NOKIA.HE, ABBN→ABBN.SW), this
module searches Yahoo by the asset's name, scores candidates by string similarity,
and extracts the corresponding ISIN where available.

Uses yfinance.Search (a different Yahoo endpoint than .info — not rate-limited
by the same quota). ISIN extraction is best-effort via Ticker.isin.
"""

import re
from difflib import SequenceMatcher

# Yahoo exchange codes → home country, for preferring primary listings over
# cross-listings (Vienna/Mexico/German regional lines of US stocks, etc.).
_EXCHANGE_COUNTRY: dict[str, set[str]] = {
    "United States": {"NMS", "NYQ", "NGM", "NCM", "ASE", "PCX", "BTS", "NAS", "NYS"},
    "Germany": {"GER", "XETRA"},
    "Switzerland": {"EBS", "SWX"},
    "Finland": {"HEL"},
    "France": {"PAR", "ENX"},
    "Sweden": {"STO"},
    "Netherlands": {"AMS"},
    "Denmark": {"CPH"},
    "Norway": {"OSL"},
    "Italy": {"MIL"},
    "Spain": {"MAD", "MCE", "BCN"},
    "Belgium": {"BRU"},
    "Austria": {"VIE"},
    "Ireland": {"ISE"},
    "Portugal": {"LIS"},
    "United Kingdom": {"LSE", "LON"},
    "Japan": {"TKS", "OSA", "JPX"},
    "China": {"SHH", "SHZ"},
    "Hong Kong": {"HKG"},
    "South Korea": {"KSC", "KOE"},
    "Australia": {"ASX"},
    "Canada": {"TOR", "TSX", "CNQ", "VAN"},
    "Brazil": {"SAO"},
    "Mexico": {"MEX"},
    "Chile": {"SGO"},
    "India": {"BSE", "NSI"},
    "Singapore": {"SES"},
    "Taiwan": {"TAI", "TWO"},
    "South Africa": {"JNB"},
}

# ETF providers deliver German country names (iShares DE); normalize to the keys above.
_COUNTRY_ALIASES = {
    "vereinigte staaten": "United States",
    "usa": "United States",
    "us": "United States",
    "deutschland": "Germany",
    "schweiz": "Switzerland",
    "finnland": "Finland",
    "frankreich": "France",
    "schweden": "Sweden",
    "niederlande": "Netherlands",
    "dänemark": "Denmark",
    "norwegen": "Norway",
    "italien": "Italy",
    "spanien": "Spain",
    "belgien": "Belgium",
    "österreich": "Austria",
    "irland": "Ireland",
    "großbritannien": "United Kingdom",
    "vereinigtes königreich": "United Kingdom",
    "südkorea": "South Korea",
    "korea": "South Korea",
    "australien": "Australia",
    "kanada": "Canada",
    "brasilien": "Brazil",
    "mexiko": "Mexico",
    "indien": "India",
    "südafrika": "South Africa",
}

# Main Yahoo suffix per country: when name search surfaces only cross-listings,
# "<identifier><suffix>" is tried directly (ORA -> ORA.PA, KBC -> KBC.BR).
_HOME_SUFFIX = {
    "United States": "",
    "Germany": ".DE",
    "Switzerland": ".SW",
    "Finland": ".HE",
    "France": ".PA",
    "Sweden": ".ST",
    "Netherlands": ".AS",
    "Denmark": ".CO",
    "Norway": ".OL",
    "Italy": ".MI",
    "Spain": ".MC",
    "Belgium": ".BR",
    "Austria": ".VI",
    "Ireland": ".IR",
    "Portugal": ".LS",
    "United Kingdom": ".L",
    "Japan": ".T",
    "Hong Kong": ".HK",
    "Australia": ".AX",
    "Canada": ".TO",
    "Brazil": ".SA",
    "Mexico": ".MX",
    "Singapore": ".SI",
    "South Africa": ".JO",
}

# Used only when the asset's country is unknown.
_PREFERRED_EXCHANGES = frozenset(
    {"NMS", "NYQ", "GER", "EBS", "HEL", "PAR", "STO", "AMS", "LSE", "TKS", "ASX", "TOR", "HKG"}
)
_DEPRIORITISE_EXCHANGES = frozenset({"PNK", "OTC", "GREY", "IOB"})  # OTC, London intl. order book
# London "international order book" lines for foreign stocks (0R2V.L = Apple).
_LSE_IOB = re.compile(r"^0[A-Z0-9]{3}\.L$")
_US_TICKER = re.compile(r"^[A-Z]{1,5}$")


_LEGAL_SUFFIX = re.compile(
    r"\b(incorporated|inc|corporation|corp|company|co|limited|ltd|plc|sa|s\.a|ag|se|nv|n\.v|"
    r"spa|s\.p\.a|asa|as|a/s|ab|oyj|holdings?|group|groupe|class [a-z])\b\.?"
)


def _clean_name(name: str) -> str:
    name = _LEGAL_SUFFIX.sub(" ", name.lower())
    return " ".join(re.sub(r"[^a-z0-9 ]+", " ", name).split())


def _name_sim(a: str, b: str) -> float:
    raw = SequenceMatcher(None, a.lower().strip(), b.lower().strip()).ratio()
    ca, cb = _clean_name(a), _clean_name(b)
    cleaned = SequenceMatcher(None, ca, cb).ratio() if ca and cb else 0.0
    return max(raw, cleaned)


def normalize_country(country: str | None) -> str | None:
    if not country:
        return None
    c = country.strip()
    return _COUNTRY_ALIASES.get(c.lower(), c)


def _exchange_matches_country(exchange: str, country: str) -> bool:
    return exchange in _EXCHANGE_COUNTRY.get(country, set())


def _candidate_score(
    candidate: dict, asset_name: str, country: str | None, identifier: str | None = None
) -> float:
    short = candidate.get("shortname") or ""
    long_ = candidate.get("longname") or ""
    sim = max(_name_sim(asset_name, short), _name_sim(asset_name, long_))

    exchange = candidate.get("exchange", "")
    symbol = (candidate.get("symbol") or "").upper()
    country = normalize_country(country)

    if exchange in _DEPRIORITISE_EXCHANGES or _LSE_IOB.match(symbol):
        sim -= 0.10
    if country in _EXCHANGE_COUNTRY:
        # Home listing beats any cross-listing of the same company.
        sim += 0.08 if _exchange_matches_country(exchange, country) else -0.10
    elif exchange in _PREFERRED_EXCHANGES:
        sim += 0.04
    # The provider's own ticker, unsuffixed, is almost always the primary line.
    home_or_unknown = country not in _EXCHANGE_COUNTRY or _exchange_matches_country(
        exchange, country
    )
    if (
        identifier
        and home_or_unknown
        and symbol.split(".")[0] == identifier.upper().replace("_", "-")
    ):
        sim += 0.10

    return max(0.0, min(sim, 1.0))


def _clean_isin(raw) -> str | None:
    if not raw or str(raw).strip() in ("-", "nan", "None", ""):
        return None
    s = str(raw).strip()
    # ISINs are 12 chars: 2-letter country code + 9 alphanumeric + check digit
    return s if len(s) == 12 and s[:2].isalpha() else None


def _home_listing_candidates(identifier: str, country: str) -> list[dict]:
    """Search the identifier with the country's main suffix (exact symbol only)."""
    import yfinance as yf

    suffix = _HOME_SUFFIX.get(country)
    if suffix is None or not identifier:
        return []
    symbol = f"{identifier.strip().upper().replace('_', '-')}{suffix}"
    try:
        quotes = yf.Search(symbol, max_results=3).quotes
    except Exception:  # noqa: BLE001 — best effort
        return []
    return [
        q
        for q in quotes
        if q.get("quoteType") == "EQUITY" and q.get("symbol", "").upper() == symbol
    ]


def resolve_by_name(
    identifier: str,
    name: str,
    country: str | None = None,
    min_score: float = 0.75,
    max_candidates: int = 6,
) -> dict | None:
    """Search Yahoo by name and return the best-matched mapping, or None.

    Returns: {yahoo_ticker, isin, matched_name, similarity_score} or None.
    """
    import yfinance as yf

    try:
        quotes = yf.Search(name, max_results=max_candidates).quotes
    except Exception as e:
        print(f"[name_resolver] Search failed for '{name}': {type(e).__name__}: {e}")
        return None

    equities = [q for q in quotes if q.get("quoteType") == "EQUITY"]
    home = normalize_country(country)
    if home in _EXCHANGE_COUNTRY and not any(
        _exchange_matches_country(q.get("exchange", ""), home) for q in equities
    ):
        equities += _home_listing_candidates(identifier, home)
    if not equities:
        return None

    scored = sorted(
        ((q, _candidate_score(q, name, country, identifier)) for q in equities),
        key=lambda x: x[1],
        reverse=True,
    )

    best_candidate, best_score = scored[0]
    if best_score < min_score:
        return None

    # US holdings come from providers under their real ticker: when search only
    # surfaces foreign lines (Arcosa -> EOB.HA), the plain ticker is the better bet.
    if (
        home == "United States"
        and _US_TICKER.match(identifier.strip().upper())
        and not _exchange_matches_country(best_candidate.get("exchange", ""), home)
    ):
        return {
            "identifier": identifier,
            "yahoo_ticker": identifier.strip().upper(),
            "isin": None,
            "matched_name": name,
            "similarity_score": round(best_score, 4),
        }

    symbol = best_candidate["symbol"]

    isin = None
    try:
        isin = _clean_isin(yf.Ticker(symbol).isin)
    except Exception:
        pass

    matched_name = best_candidate.get("longname") or best_candidate.get("shortname") or symbol

    return {
        "identifier": identifier,
        "yahoo_ticker": symbol,
        "isin": isin,
        "matched_name": matched_name,
        "similarity_score": round(best_score, 4),
    }


def looks_like_cross_listing(yahoo_ticker: str, country: str | None) -> bool:
    """True when a stored mapping points away from the asset's home market
    (AAPL -> 0R2V.L, NVDA -> NVDA.MX, KBC -> KBC.VI for a Belgian stock)."""
    home = normalize_country(country)
    if not yahoo_ticker or home not in _EXCHANGE_COUNTRY:
        return False
    t = yahoo_ticker.upper()
    if home == "United States":
        return "." in t
    suffix = _HOME_SUFFIX.get(home)
    return bool(suffix) and not t.endswith(suffix.upper())
