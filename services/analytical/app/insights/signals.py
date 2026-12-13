"""Rule-based developments and warning signs from annual financials.

Each rule is small and explainable: it states what it measured and the numbers
behind it, so the UI can show a badge and the AI can cite the evidence. Tone is
positive / warning / neutral — descriptive, never a buy/sell call.
"""

from __future__ import annotations

from datetime import date

WINDOW = 3  # years compared for trends


def developments(periods: list[dict], ratios: list[dict], earnings: list[dict]) -> list[dict]:
    """`periods`/`ratios` annual, newest-first (build_financials output)."""
    out: list[dict] = []
    for rule in (
        _profitability,
        _margin_trend,
        _growth_trend,
        _cash_conversion,
        _share_count,
        _balance_sheet,
        _earnings_surprises,
    ):
        try:
            out.extend(rule(periods, ratios, earnings))
        except (TypeError, ZeroDivisionError, ValueError, KeyError):
            continue  # a rule with odd data stays silent rather than guessing
    order = {"warning": 0, "positive": 1, "neutral": 2}
    return sorted(out, key=lambda s: order[s["tone"]])


def _signal(id_, tone, title, detail, **values):
    return {"id": id_, "tone": tone, "title": title, "detail": detail, "values": values}


def _pct(x: float) -> str:
    return f"{x * 100:.1f}%"


def _pp(x: float) -> str:
    return f"{x * 100:+.1f} pp"


def _years(a: dict, b: dict) -> int:
    d = (date.fromisoformat(a["period_end"]) - date.fromisoformat(b["period_end"])).days
    return max(1, round(d / 365.25))


def _fy(p: dict) -> str:
    return f"FY{p['period_end'][:4]}"


def _profitability(periods, ratios, earnings):
    if len(periods) < 2:
        return []
    ni, prev = periods[0].get("net_income"), periods[1].get("net_income")
    if ni is None:
        return []
    if ni < 0 and prev is not None and prev < 0:
        return [
            _signal(
                "losses",
                "warning",
                "Loss-making",
                f"Net loss in both {_fy(periods[0])} and {_fy(periods[1])}.",
            )
        ]
    if ni < 0:
        return [
            _signal(
                "turned_loss",
                "warning",
                "Swung to a loss",
                f"Net loss in {_fy(periods[0])} after a profit the year before.",
            )
        ]
    if prev is not None and prev < 0:
        return [
            _signal(
                "turned_profit",
                "positive",
                "Turned profitable",
                f"Net profit in {_fy(periods[0])} after a loss the year before.",
            )
        ]
    return []


def _margin_trend(periods, ratios, earnings):
    if len(ratios) <= WINDOW:
        return []
    for key, label in (("operating_margin", "Operating margin"), ("net_margin", "Net margin")):
        now, then = ratios[0].get(key), ratios[WINDOW].get(key)
        if now is None or then is None:
            continue
        delta = now - then
        span = f"{_fy(periods[WINDOW])} → {_fy(periods[0])}"
        if delta >= 0.03:
            return [
                _signal(
                    "margin_expanding",
                    "positive",
                    f"{label} expanding",
                    f"{_pct(then)} → {_pct(now)} ({_pp(delta)}, {span}).",
                    metric=key,
                    start=then,
                    end=now,
                )
            ]
        if delta <= -0.03:
            return [
                _signal(
                    "margin_contracting",
                    "warning",
                    f"{label} shrinking",
                    f"{_pct(then)} → {_pct(now)} ({_pp(delta)}, {span}).",
                    metric=key,
                    start=then,
                    end=now,
                )
            ]
        return []
    return []


def _growth_trend(periods, ratios, earnings):
    growth = [r.get("revenue_growth") for r in ratios[: WINDOW + 1]]
    latest = growth[0] if growth else None
    if latest is None:
        return []
    if latest < 0:
        return [
            _signal(
                "revenue_decline",
                "warning",
                "Revenue declining",
                f"Revenue {_pct(latest)} in {_fy(periods[0])}.",
                latest=latest,
            )
        ]
    prior = [g for g in growth[1:] if g is not None]
    if len(prior) < 2:
        return []
    avg = sum(prior) / len(prior)
    if latest - avg >= 0.05:
        return [
            _signal(
                "growth_accelerating",
                "positive",
                "Growth accelerating",
                f"Revenue +{_pct(latest)} in {_fy(periods[0])} vs. an average of "
                f"{_pct(avg)} in the {len(prior)} years before.",
                latest=latest,
                prior_avg=avg,
            )
        ]
    if avg - latest >= 0.05:
        return [
            _signal(
                "growth_slowing",
                "neutral",
                "Growth slowing",
                f"Revenue +{_pct(latest)} in {_fy(periods[0])} vs. an average of "
                f"{_pct(avg)} in the {len(prior)} years before.",
                latest=latest,
                prior_avg=avg,
            )
        ]
    return []


def _cash_conversion(periods, ratios, earnings):
    window = periods[:WINDOW]
    pairs = [(p.get("free_cash_flow"), p.get("net_income")) for p in window]
    if len(pairs) < WINDOW or any(f is None or n is None for f, n in pairs):
        return []
    fcf, ni = sum(f for f, _ in pairs), sum(n for _, n in pairs)
    if ni <= 0:
        return []
    ratio = fcf / ni
    detail = (
        f"Free cash flow was {ratio * 100:.0f}% of net income over "
        f"{_fy(window[-1])}–{_fy(window[0])}."
    )
    if ratio < 0.7:
        return [
            _signal(
                "weak_cash_conversion",
                "warning",
                "Profit not fully backed by cash",
                detail + " Earnings may rely on accruals, heavy investment or working capital.",
                ratio=ratio,
            )
        ]
    if ratio > 1.1:
        return [
            _signal(
                "strong_cash_conversion", "positive", "Strong cash conversion", detail, ratio=ratio
            )
        ]
    return []


def _share_count(periods, ratios, earnings):
    if len(periods) <= WINDOW:
        return []
    now, then = periods[0].get("diluted_shares"), periods[WINDOW].get("diluted_shares")
    if not now or not then:
        return []
    years = _years(periods[0], periods[WINDOW])
    rate = (now / then) ** (1 / years) - 1
    if rate >= 0.02:
        return [
            _signal(
                "dilution",
                "warning",
                "Shareholders being diluted",
                f"Diluted share count growing {_pct(rate)} a year over {years} years.",
                rate=rate,
            )
        ]
    if rate <= -0.01:
        buyback = periods[0].get("share_buybacks")
        extra = (
            f" ({_fy(periods[0])} buybacks: {buyback / 1e9:.1f}B)"
            if buyback and buyback > 1e9
            else ""
        )
        return [
            _signal(
                "buybacks",
                "positive",
                "Share count shrinking",
                f"Diluted shares down {_pct(-rate)} a year over {years} years{extra}.",
                rate=rate,
            )
        ]
    return []


def _balance_sheet(periods, ratios, earnings):
    p = periods[0]
    cash, debt = p.get("cash"), p.get("total_debt")
    out = []
    if cash is not None and debt is not None and cash > debt and cash > 0:
        out.append(
            _signal(
                "net_cash",
                "positive",
                "Net cash position",
                f"Cash exceeds total debt in {_fy(p)}.",
                cash=cash,
                debt=debt,
            )
        )
    if len(ratios) > WINDOW:
        now, then = ratios[0].get("debt_to_equity"), ratios[WINDOW].get("debt_to_equity")
        if now is not None and then is not None and now - then >= 0.5 and now >= 1.0:
            out.append(
                _signal(
                    "leverage_rising",
                    "warning",
                    "Leverage rising",
                    f"Debt/equity {then:.2f} → {now:.2f} ({_fy(periods[WINDOW])} → {_fy(p)}).",
                    start=then,
                    end=now,
                )
            )
    return out


def _earnings_surprises(periods, ratios, earnings):
    recent = [
        e
        for e in earnings[:4]
        if e.get("eps_actual") is not None and e.get("eps_estimate") is not None
    ]
    if len(recent) < 3:
        return []
    beats = sum(e["eps_actual"] > e["eps_estimate"] for e in recent)
    misses = sum(e["eps_actual"] < e["eps_estimate"] for e in recent)
    if beats == len(recent):
        return [
            _signal(
                "beat_streak",
                "positive",
                "Beat estimates every quarter",
                f"EPS above analyst estimates in all of the last {len(recent)} quarters.",
            )
        ]
    if misses >= 2:
        return [
            _signal(
                "estimate_misses",
                "warning",
                "Missing estimates",
                f"EPS below analyst estimates in {misses} of the last {len(recent)} quarters.",
            )
        ]
    return []
