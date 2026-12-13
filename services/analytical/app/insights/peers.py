"""Where a stock sits among its sector peers (percentile ranks + medians)."""

from __future__ import annotations

from statistics import median

MIN_PEERS = 12  # below this a percentile is anecdote, not statistics

# Metric -> True when lower is "cheaper"/"safer". Percentiles are always
# "share of peers with a lower value"; the flag only tells the UI how to color.
METRICS = {
    "trailing_pe": True,
    "forward_pe": True,
    "price_to_book": True,
    "ev_to_ebitda": True,
    "dividend_yield": False,
    "return_on_equity": False,
    "profit_margin": False,
    "operating_margin": False,
    "revenue_growth": False,
    "debt_to_equity": True,
    "market_cap": False,
}


def peer_percentiles(target: dict, peers: list[dict], industry: str | None = None) -> dict:
    """`target`: the stock's metric values. `peers`: rows of the same sector
    (may include the stock itself, which is excluded by ticker)."""
    ticker = target.get("ticker")
    rows = [r for r in peers if r.get("ticker") != ticker]
    # Prefer the narrower industry group when it alone is big enough.
    group, label = rows, "sector"
    if industry:
        same = [r for r in rows if r.get("industry") == industry]
        if len(same) >= MIN_PEERS:
            group, label = same, "industry"

    metrics = {}
    for key, lower_is_cheaper in METRICS.items():
        values = sorted(r[key] for r in group if r.get(key) is not None)
        value = target.get(key)
        if len(values) < MIN_PEERS:
            continue
        entry = {
            "median": round(median(values), 4),
            "n": len(values),
            "lower_is_cheaper": lower_is_cheaper,
            "value": value,
        }
        if value is not None:
            below = sum(v < value for v in values)
            equal = sum(v == value for v in values)
            entry["percentile"] = round((below + 0.5 * equal) / len(values), 3)
        metrics[key] = entry

    return {"group": label, "group_size": len(group), "metrics": metrics}


def outliers(peer: dict, low: float = 0.1, high: float = 0.9) -> list[dict]:
    """Metrics in the bottom/top decile of the peer group."""
    out = []
    for key, m in peer.get("metrics", {}).items():
        pct = m.get("percentile")
        if pct is None or key == "market_cap":
            continue
        if pct >= high or pct <= low:
            out.append(
                {
                    "metric": key,
                    "percentile": pct,
                    "value": m["value"],
                    "median": m["median"],
                    "side": "high" if pct >= high else "low",
                }
            )
    return out
