"""Blended (look-through) valuation — the first M2 metric.

Aggregation note (this matters and is easy to get wrong):
a portfolio's P/E is NOT the weighted *arithmetic* mean of constituent P/Es —
that overweights expensive names. The correct figure is

    portfolio P/E = (total value) / (total earnings)
                  = 1 / weighted-average earnings yield
                  = Σ w_i / Σ (w_i / PE_i)          [weighted harmonic mean]

P/B aggregates the same way. Dividend yield IS additive in value terms, so it
uses the weighted arithmetic mean.

Coverage is reported per metric: the fraction of total portfolio weight the
figure actually reflects, so a blended P/E built from 60% of the book is never
mistaken for the whole portfolio.
"""

from collections import defaultdict
from datetime import UTC, datetime

from ..enrichment.base import EnrichmentSource
from ..enrichment.resolver import resolve_yahoo_ticker

# Market-cap tier thresholds (USD)
_LARGE_CAP = 10_000_000_000   # $10B+
_MID_CAP   =  2_000_000_000   # $2B–$10B
# small cap: < $2B

_MAX_SECURITIES_PER_SECTOR = 20  # cap the dropdown list per sector


def _weighted_harmonic(pairs: list[tuple[float, float]]) -> float | None:
    # pairs: (weight, ratio) with ratio > 0. Returns Σw / Σ(w/ratio).
    numerator = sum(w for w, _ in pairs)
    denominator = sum(w / r for w, r in pairs)
    return numerator / denominator if denominator > 0 else None


def _weighted_mean(pairs: list[tuple[float, float]]) -> float | None:
    total = sum(w for w, _ in pairs)
    return sum(w * v for w, v in pairs) / total if total > 0 else None


def _metric(value: float | None, pairs: list[tuple[float, float]], denominator: float) -> dict:
    included = sum(w for w, _ in pairs)
    coverage = included / denominator if denominator > 0 else 0.0
    return {
        "value": round(value, 4) if value is not None else None,
        "coverage": round(coverage, 4),
        "n": len(pairs),
    }


DEFAULT_MIN_WEIGHT = 0.001  # 10 bps of the total portfolio
DEFAULT_MAX_HOLDINGS = 200  # latency safety cap on live fetches


def compute_blended_valuation(
    securities,
    source: EnrichmentSource,
    min_weight: float = DEFAULT_MIN_WEIGHT,
    max_holdings: int = DEFAULT_MAX_HOLDINGS,
) -> dict:
    total_weight = sum(max(s.weight, 0.0) for s in securities)  # noqa: F841
    equities = [s for s in securities if s.security_type and s.security_type.lower() == "equity"]
    equity_weight = sum(max(s.weight, 0.0) for s in equities)

    # Track total equity weight + value per sector across ALL equities so the
    # per-sector denominators and totals are honest (include sub-threshold holdings).
    sector_equity_weights: dict[str, float] = defaultdict(float)
    sector_values: dict[str, float] = defaultdict(float)
    for s in equities:
        sector = (s.sector or "").strip() or "Other"
        sector_equity_weights[sector] += max(s.weight, 0.0)
        sector_values[sector] += max(s.value, 0.0)

    # Enrich every equity at/above the materiality threshold (default 10 bps of
    # the total portfolio), largest first, with a hard cap so an ultra-broad book
    # can't blow up latency. Sub-threshold positions can't move a weighted metric.
    material = sorted(
        (s for s in equities if max(s.weight, 0.0) >= min_weight),
        key=lambda s: max(s.weight, 0.0),
        reverse=True,
    )
    considered = material[:max_holdings]
    capped = len(material) > max_holdings

    resolved: list[tuple[object, str]] = []
    unresolved: list[str] = []
    for security in considered:
        ticker = resolve_yahoo_ticker(security.identifier, security.security_type)
        if ticker:
            resolved.append((security, ticker))
        else:
            unresolved.append(security.identifier)

    tickers = sorted({ticker for _, ticker in resolved})
    fundamentals = source.fetch(tickers) if tickers else {}

    # Portfolio-wide metric pairs
    pe_pairs:       list[tuple[float, float]] = []
    fpe_pairs:      list[tuple[float, float]] = []
    pb_pairs:       list[tuple[float, float]] = []
    peg_pairs:      list[tuple[float, float]] = []
    evebitda_pairs: list[tuple[float, float]] = []
    dy_pairs:       list[tuple[float, float]] = []
    roe_pairs:      list[tuple[float, float]] = []
    pm_pairs:       list[tuple[float, float]] = []
    de_pairs:       list[tuple[float, float]] = []
    resolved_weight = 0.0
    resolved_count = 0

    # Per-sector aggregate pairs (P/E and P/B — most interpretable for comparison)
    sector_pe: dict[str, list[tuple[float, float]]] = defaultdict(list)
    sector_pb: dict[str, list[tuple[float, float]]] = defaultdict(list)

    # Per-security fundamentals lookup (identifier → data) for the sector dropdown
    resolved_by_id: dict[str, object] = {}

    # Market-cap tier accumulation
    cap_weights = {"large": 0.0, "mid": 0.0, "small": 0.0}
    cap_covered_weight = 0.0

    for security, ticker in resolved:
        data = fundamentals.get(ticker)
        if not data:
            unresolved.append(security.identifier)
            continue

        weight = max(security.weight, 0.0)
        resolved_count += 1
        resolved_weight += weight
        sector = (security.sector or "").strip() or "Other"
        resolved_by_id[security.identifier] = data

        if data.trailing_pe:
            pe_pairs.append((weight, data.trailing_pe))
            sector_pe[sector].append((weight, data.trailing_pe))
        if data.forward_pe:
            fpe_pairs.append((weight, data.forward_pe))
        if data.price_to_book:
            pb_pairs.append((weight, data.price_to_book))
            sector_pb[sector].append((weight, data.price_to_book))
        if data.peg_ratio:
            peg_pairs.append((weight, data.peg_ratio))
        if data.ev_to_ebitda:
            evebitda_pairs.append((weight, data.ev_to_ebitda))
        if data.dividend_yield is not None:
            dy_pairs.append((weight, data.dividend_yield))
        if data.return_on_equity is not None:
            roe_pairs.append((weight, data.return_on_equity))
        if data.profit_margin is not None:
            pm_pairs.append((weight, data.profit_margin))
        if data.debt_to_equity is not None:
            de_pairs.append((weight, data.debt_to_equity))

        if data.market_cap:
            cap_covered_weight += weight
            if data.market_cap >= _LARGE_CAP:
                cap_weights["large"] += weight
            elif data.market_cap >= _MID_CAP:
                cap_weights["mid"] += weight
            else:
                cap_weights["small"] += weight

    # Build per-sector security lists from all material equities (not just resolved
    # ones), so the dropdown shows all large positions even without fundamentals.
    sector_securities: dict[str, list] = defaultdict(list)
    for security in considered:
        sector = (security.sector or "").strip() or "Other"
        weight = max(security.weight, 0.0)
        data = resolved_by_id.get(security.identifier)
        sector_securities[sector].append({
            "identifier": security.identifier,
            "name": security.name,
            "weight": round(weight, 6),
            "value": round(max(security.value, 0.0), 2),
            "pe": data.trailing_pe if data else None,
            "pb": data.price_to_book if data else None,
        })

    def metric(value, pairs):
        return _metric(value, pairs, equity_weight)

    # Per-sector breakdown — sorted by sector equity weight descending
    sector_breakdown = sorted(
        [
            {
                "sector": sector,
                "equity_weight": round(w, 4),
                "value": round(sector_values.get(sector, 0.0), 2),
                "pe": _metric(
                    _weighted_harmonic(sector_pe.get(sector, [])), sector_pe.get(sector, []), w
                ),
                "pb": _metric(
                    _weighted_harmonic(sector_pb.get(sector, [])), sector_pb.get(sector, []), w
                ),
                "securities": sorted(
                    sector_securities.get(sector, []),
                    key=lambda x: -x["weight"],
                )[:_MAX_SECURITIES_PER_SECTOR],
            }
            for sector, w in sector_equity_weights.items()
        ],
        key=lambda x: -x["equity_weight"],
    )

    return {
        "source": source.name,
        "as_of": datetime.now(UTC).isoformat(),
        "metrics": {
            "blended_pe":       metric(_weighted_harmonic(pe_pairs),       pe_pairs),
            "forward_pe":       metric(_weighted_harmonic(fpe_pairs),      fpe_pairs),
            "blended_pb":       metric(_weighted_harmonic(pb_pairs),       pb_pairs),
            "peg_ratio":        metric(_weighted_harmonic(peg_pairs),      peg_pairs),
            "ev_to_ebitda":     metric(_weighted_harmonic(evebitda_pairs), evebitda_pairs),
            "dividend_yield":   metric(_weighted_mean(dy_pairs),           dy_pairs),
            "return_on_equity": metric(_weighted_mean(roe_pairs),          roe_pairs),
            "profit_margin":    metric(_weighted_mean(pm_pairs),           pm_pairs),
            "debt_to_equity":   metric(_weighted_mean(de_pairs),           de_pairs),
        },
        "universe": {
            "securities_total": len(securities),
            "equity_total": len(equities),
            "equity_considered": len(considered),
            "min_weight_threshold": min_weight,
            "capped": capped,
            "equity_weight": round(equity_weight, 4),
            "resolved": resolved_count,
            "resolved_weight": round(resolved_weight, 4),
            "unresolved_sample": unresolved[:20],
        },
        "sector_breakdown": sector_breakdown,
        "market_cap": {
            "large_cap_weight": round(cap_weights["large"], 4),
            "mid_cap_weight":   round(cap_weights["mid"],   4),
            "small_cap_weight": round(cap_weights["small"], 4),
            "covered_weight":   round(cap_covered_weight,   4),
        },
    }
