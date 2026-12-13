"""SEC EDGAR XBRL "company facts" -> normalized annual periods.

Free and official, no key; the SEC requires a descriptive User-Agent with a
contact (SEC_USER_AGENT, e.g. "Aumora admin@yourdomain"). Unset -> disabled.
Covers US filers (us-gaap, 10-K) and foreign SEC filers (ifrs-full, 20-F/40-F),
typically 10–15 fiscal years. Annual only: 10-Q flows are year-to-date and
would need de-cumulating, so quarterly data comes from Yahoo.

Fair access: ~10 req/s allowed; we make at most two requests per lookup and
cache both the ticker map and each company's normalized result in-process.
"""

from __future__ import annotations

import difflib
import gzip
import json
import math
import re
import threading
import time
import urllib.request
from datetime import date

from .items import ALL_ITEMS, finalize_period

TICKERS_URL = "https://www.sec.gov/files/company_tickers.json"
FACTS_URL = "https://data.sec.gov/api/xbrl/companyfacts/CIK{cik:010d}.json"
ANNUAL_FORMS = {"10-K", "10-K/A", "20-F", "20-F/A", "40-F", "40-F/A"}
TICKERS_TTL = 24 * 3600
FACTS_TTL = 12 * 3600
FACTS_CACHE_MAX = 64

US_GAAP: dict[str, tuple[str, ...]] = {
    "revenue": (
        "RevenueFromContractWithCustomerExcludingAssessedTax",
        "Revenues",
        "SalesRevenueNet",
        "RevenueFromContractWithCustomerIncludingAssessedTax",
        "SalesRevenueGoodsNet",
    ),
    "gross_profit": ("GrossProfit",),
    "operating_income": ("OperatingIncomeLoss",),
    "net_income": (
        "NetIncomeLoss",
        "NetIncomeLossAvailableToCommonStockholdersBasic",
        "ProfitLoss",
    ),
    "research_development": (
        "ResearchAndDevelopmentExpense",
        "ResearchAndDevelopmentExpenseExcludingAcquiredInProcessCost",
    ),
    "diluted_eps": ("EarningsPerShareDiluted", "EarningsPerShareBasicAndDiluted"),
    "diluted_shares": ("WeightedAverageNumberOfDilutedSharesOutstanding",),
    "operating_cash_flow": (
        "NetCashProvidedByUsedInOperatingActivities",
        "NetCashProvidedByUsedInOperatingActivitiesContinuingOperations",
    ),
    "capex": ("PaymentsToAcquirePropertyPlantAndEquipment", "PaymentsToAcquireProductiveAssets"),
    "dividends_paid": ("PaymentsOfDividends", "PaymentsOfDividendsCommonStock"),
    "share_buybacks": ("PaymentsForRepurchaseOfCommonStock",),
    "total_assets": ("Assets",),
    "total_liabilities": ("Liabilities",),
    "total_equity": (
        "StockholdersEquity",
        "StockholdersEquityIncludingPortionAttributableToNoncontrollingInterest",
    ),
    "cash": (
        "CashAndCashEquivalentsAtCarryingValue",
        "CashCashEquivalentsRestrictedCashAndRestrictedCashEquivalents",
    ),
}
# us-gaap has no single "total debt" tag; summed from these parts (see _total_debt).
US_GAAP_DEBT = {
    "long_term": ("LongTermDebt",),
    "long_term_noncurrent": ("LongTermDebtNoncurrent",),
    "long_term_current": ("LongTermDebtCurrent",),
    "short_term": ("CommercialPaper", "ShortTermBorrowings"),
}

IFRS: dict[str, tuple[str, ...]] = {
    "revenue": ("Revenue", "RevenueFromContractsWithCustomers"),
    "gross_profit": ("GrossProfit",),
    "operating_income": ("ProfitLossFromOperatingActivities",),
    "net_income": ("ProfitLossAttributableToOwnersOfParent", "ProfitLoss"),
    "research_development": ("ResearchAndDevelopmentExpense",),
    "diluted_eps": (
        "DilutedEarningsLossPerShare",
        "DilutedEarningsLossPerShareFromContinuingOperations",
    ),
    "diluted_shares": ("AdjustedWeightedAverageShares",),
    "operating_cash_flow": ("CashFlowsFromUsedInOperatingActivities",),
    "capex": (
        "PurchaseOfPropertyPlantAndEquipmentClassifiedAsInvestingActivities",
        "PurchaseOfPropertyPlantAndEquipment",
        # Broader (incl. intangibles) — what e.g. SAP reports as its capex line.
        "PurchaseOfPropertyPlantAndEquipmentIntangibleAssetsOtherThanGoodwillInvestmentPropertyAndOtherNoncurrentAssets",
    ),
    "dividends_paid": (
        "DividendsPaidToEquityHoldersOfParentClassifiedAsFinancingActivities",
        "DividendsPaidClassifiedAsFinancingActivities",
        "DividendsPaid",
    ),
    "share_buybacks": ("PaymentsToAcquireOrRedeemEntitysShares", "PurchaseOfTreasuryShares"),
    "total_assets": ("Assets",),
    "total_liabilities": ("Liabilities",),
    "total_equity": ("EquityAttributableToOwnersOfParent", "Equity"),
    "cash": ("CashAndCashEquivalents",),
    "total_debt": ("Borrowings",),
}
# IFRS fallback when "Borrowings" is not tagged: long-term + current borrowings.
IFRS_DEBT_PARTS = ("LongtermBorrowings", "CurrentBorrowingsAndCurrentPortionOfNoncurrentBorrowings")

# Plausible stock-split factors (and their inverses for reverse splits).
_SPLIT_FACTORS = (1.5, 2, 3, 4, 5, 6, 7, 8, 10, 15, 20, 25, 30, 40, 50)

_INSTANT_ITEMS = {"total_assets", "total_liabilities", "total_equity", "cash", "total_debt"}
_NAME_NOISE = re.compile(
    r"\b(inc|incorporated|corp|corporation|co|company|the|se|ag|sa|nv|n\.v|plc|ltd|limited|"
    r"holdings?|group|spa|s\.p\.a|asa|ab|oyj|kgaa|adr|ads|class [a-z]|cl [a-z]|reg|regs)\b"
)


def _norm_name(name: str) -> str:
    name = re.sub(r"[^a-z0-9 ]", " ", (name or "").lower())
    return re.sub(r"\s+", " ", _NAME_NOISE.sub(" ", name)).strip()


def names_match(a: str, b: str) -> bool:
    na, nb = _norm_name(a), _norm_name(b)
    if not na or not nb:
        return False
    if na == nb or na.startswith(nb + " ") or nb.startswith(na + " "):
        return True
    return difflib.SequenceMatcher(None, na, nb).ratio() >= 0.85


# ---------------------------------------------------------------------------
# Parsing (pure; unit-tested on real trimmed companyfacts)
# ---------------------------------------------------------------------------


def _pick_unit(units: dict, item: str, currency: str | None = None) -> tuple[str, list] | None:
    """Pick the unit for an item. Monetary items follow the reporting `currency`
    when known (20-F filers often add USD convenience translations)."""
    if not units:
        return None
    if item == "diluted_eps":
        cands = {u: r for u, r in units.items() if u.endswith("/shares")}
        preferred = f"{currency}/shares" if currency else None
    elif item == "diluted_shares":
        cands = {u: r for u, r in units.items() if u == "shares"}
        preferred = None
    else:
        cands = {u: r for u, r in units.items() if "/" not in u and u not in ("shares", "pure")}
        preferred = currency
    if not cands:
        return None
    if preferred and preferred in cands:
        return preferred, cands[preferred]
    if preferred:
        return None  # only other currencies: don't mix them into one series
    unit = max(cands, key=lambda u: len(cands[u]))
    return unit, cands[unit]


def _annual_values(rows: list, instant: bool) -> dict[str, float]:
    """end-date -> value from annual filings; the latest filing wins (restatements)."""
    best: dict[str, tuple[str, float]] = {}
    for r in rows:
        if r.get("form") not in ANNUAL_FORMS or "val" not in r or "end" not in r:
            continue
        if instant:
            if r.get("start"):
                continue
        else:
            if not r.get("start"):
                continue
            days = (date.fromisoformat(r["end"]) - date.fromisoformat(r["start"])).days
            if not 340 <= days <= 380:  # full fiscal year only (drops Q4-only rows)
                continue
        filed = r.get("filed", "")
        if r["end"] not in best or filed >= best[r["end"]][0]:
            best[r["end"]] = (filed, float(r["val"]))
    return {end: v for end, (_, v) in best.items()}


def _series(
    facts_ns: dict, tags: tuple[str, ...], item: str, instant: bool, currency: str | None = None
):
    """Merge tag fallbacks per end date (first tag in priority order wins)."""
    merged: dict[str, float] = {}
    unit_seen = None
    for tag in tags:
        picked = _pick_unit((facts_ns.get(tag) or {}).get("units", {}), item, currency)
        if not picked:
            continue
        unit, rows = picked
        unit_seen = unit_seen or unit
        for end, v in _annual_values(rows, instant).items():
            merged.setdefault(end, v)
    return merged, unit_seen


def _near(values: dict[str, float], end: str, tolerance_days: int = 7) -> float | None:
    if end in values:
        return values[end]
    target = date.fromisoformat(end)
    for e, v in values.items():
        if abs((date.fromisoformat(e) - target).days) <= tolerance_days:
            return v
    return None


def parse_companyfacts(data: dict, max_periods: int) -> dict | None:
    facts = data.get("facts") or {}
    if "us-gaap" in facts:
        ns, mapping = facts["us-gaap"], US_GAAP
    elif "ifrs-full" in facts:
        ns, mapping = facts["ifrs-full"], IFRS
    else:
        return None

    # Reporting currency first (from revenue, else net income), then every
    # monetary series in that currency only.
    currency = (
        _series(ns, mapping["revenue"], "revenue", False)[1]
        or _series(ns, mapping["net_income"], "net_income", False)[1]
    )
    series = {
        item: _series(ns, tags, item, instant=item in _INSTANT_ITEMS, currency=currency)[0]
        for item, tags in mapping.items()
    }
    if mapping is US_GAAP:
        series["total_debt"] = _total_debt(ns, currency)
    elif not series.get("total_debt"):
        series["total_debt"] = _sum_parts(ns, IFRS_DEBT_PARTS, currency)

    # Fiscal year ends = where the income statement has annual figures.
    ends = sorted(set(series.get("revenue", {})) | set(series.get("net_income", {})), reverse=True)
    if not ends:
        return None

    periods = []
    for end in ends[:max_periods]:
        row = {"period_end": end}
        for item in ALL_ITEMS:
            values = series.get(item) or {}
            row[item] = _near(values, end) if item in _INSTANT_ITEMS else values.get(end)
        periods.append(finalize_period(row))
    split_adjusted = adjust_for_splits(periods)

    return {
        "source": "sec",
        "name": data.get("entityName"),
        "currency": currency,
        "periods": periods,
        "earnings": [],
        "split_adjusted": split_adjusted,
    }


def adjust_for_splits(periods: list[dict]) -> bool:
    """Put per-share figures on the latest share basis. Filings restate EPS for a
    split only in the years they re-present, so older years stay on the pre-split
    basis (Apple FY2017 EPS 9.21 vs 2.98 a year later). A jump in implied shares
    (net income / EPS) close to a split factor marks the split; older periods'
    EPS and share counts are rescaled. Periods are newest first, mutated in place."""

    def implied_shares(p):
        ni, eps = p.get("net_income"), p.get("diluted_eps")
        return ni / eps if ni and eps and ni * eps > 0 else p.get("diluted_shares")

    # Raw (as-filed) share bases for every period first, so each split is
    # detected once from unadjusted neighbours.
    raw = [implied_shares(p) for p in periods]
    factor, adjusted = 1.0, False
    for k in range(1, len(periods)):
        if raw[k - 1] and raw[k]:
            factor *= _split_step(raw[k - 1] / raw[k])
        if factor != 1.0:
            older = periods[k]
            if older.get("diluted_eps") is not None:
                older["diluted_eps"] = round(older["diluted_eps"] / factor, 6)
            if older.get("diluted_shares") is not None:
                older["diluted_shares"] = older["diluted_shares"] * factor
            adjusted = True
    return adjusted


def _split_step(ratio: float) -> float:
    """Split factor implied by a year-over-year share-count ratio, or 1.0. Normal
    buybacks/issuance move shares well under 1.4x a year."""
    if 1 / 1.4 < ratio < 1.4:
        return 1.0
    candidates = list(_SPLIT_FACTORS) + [1 / f for f in _SPLIT_FACTORS]
    best = min(candidates, key=lambda f: abs(math.log(ratio / f)))
    return best if abs(math.log(ratio / best)) < math.log(1.12) else 1.0


def _sum_parts(ns: dict, tags: tuple[str, ...], currency: str | None) -> dict[str, float]:
    out: dict[str, float] = {}
    for tag in tags:
        for end, v in _series(ns, (tag,), "total_debt", True, currency)[0].items():
            out[end] = out.get(end, 0.0) + v
    return out


def _total_debt(ns: dict, currency: str | None) -> dict[str, float]:
    parts = {
        k: _series(ns, tags, k, instant=True, currency=currency)[0]
        for k, tags in US_GAAP_DEBT.items()
    }
    ends = set(parts["long_term"]) | set(parts["long_term_noncurrent"])
    out = {}
    for end in ends:
        lt = parts["long_term"].get(end)
        if lt is None:
            lt = parts["long_term_noncurrent"].get(end, 0.0) + parts["long_term_current"].get(
                end, 0.0
            )
        out[end] = lt + parts["short_term"].get(end, 0.0)
    return out


# ---------------------------------------------------------------------------
# Network + caches
# ---------------------------------------------------------------------------


class EdgarFinancials:
    name = "sec"

    def __init__(self, user_agent: str | None, timeout: float = 20.0):
        self.user_agent = (user_agent or "").strip()
        self.timeout = timeout
        self._lock = threading.Lock()
        self._tickers: tuple[float, dict] | None = None
        self._facts: dict[int, tuple[float, dict | None]] = {}

    @property
    def enabled(self) -> bool:
        return bool(self.user_agent)

    def _get_json(self, url: str) -> dict:
        req = urllib.request.Request(
            url,
            headers={
                "User-Agent": self.user_agent,
                "Accept-Encoding": "gzip",
                "Accept": "application/json",
            },
        )
        with urllib.request.urlopen(req, timeout=self.timeout) as resp:  # noqa: S310 — fixed SEC hosts
            body = resp.read()
            if resp.headers.get("Content-Encoding") == "gzip":
                body = gzip.decompress(body)
        return json.loads(body)

    def _ticker_map(self) -> dict:
        with self._lock:
            if self._tickers and time.time() - self._tickers[0] < TICKERS_TTL:
                return self._tickers[1]
        raw = self._get_json(TICKERS_URL)
        mapping = {
            v["ticker"].upper(): (int(v["cik_str"]), v.get("title", "")) for v in raw.values()
        }
        with self._lock:
            self._tickers = (time.time(), mapping)
        return mapping

    def match_cik(self, yahoo_ticker: str, name: str | None) -> int | None:
        """US listings (no exchange suffix) match on ticker alone. A suffixed listing
        (SAP.DE) must also match the SEC entity's name: base symbols collide across
        exchanges (AIR.PA is Airbus, AIR in the US is AAR Corp)."""
        symbol = (yahoo_ticker or "").upper()
        base, _, suffix = symbol.partition(".")
        hit = self._ticker_map().get(base)
        if not hit:
            return None
        cik, title = hit
        if suffix and not names_match(title, name or ""):
            return None
        return cik

    def fetch(self, cik: int, max_periods: int) -> dict | None:
        with self._lock:
            cached = self._facts.get(cik)
            if cached and time.time() - cached[0] < FACTS_TTL:
                result = cached[1]
                return None if result is None else _limit(result, max_periods)
        try:
            # Parse a generous window once; callers slice what they asked for.
            result = parse_companyfacts(self._get_json(FACTS_URL.format(cik=cik)), max_periods=20)
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
            result = None
        with self._lock:
            if len(self._facts) >= FACTS_CACHE_MAX:
                self._facts.pop(next(iter(self._facts)))
            self._facts[cik] = (time.time(), result)
        return None if result is None else _limit(result, max_periods)


def _limit(result: dict, max_periods: int) -> dict:
    return {**result, "periods": result["periods"][:max_periods]}
