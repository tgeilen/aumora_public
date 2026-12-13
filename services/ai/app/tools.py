"""Tools the model may call — each one reads a Rails Core endpoint (VISION §6.1).

The engine computes, the AI narrates: these tools never calculate anything here,
they fetch already-computed facts from Core's read API and hand the JSON back to
the model. They exist for what the in-context snapshot deliberately omits — the
parameterized analytics (valuation, risk) and the long tail of holdings beyond the
snapshot's top names (ROADMAP M3 slice 2).

Core is reached on the internal `coolify` network as `http://web:3000`
(`CORE_BASE_URL`), authenticated by forwarding the user's bearer token, so a tool
call is scoped to exactly the portfolios that user may see. The portfolio id is
fixed by the request context, never chosen by the model.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from datetime import date, timedelta

import httpx

from .llm import ToolSpec


@dataclass
class ToolContext:
    """Per-request execution context — the fixed portfolio + how to reach Core.
    `client` is injectable so tests run offline; in prod a client is created and
    closed per call."""

    core_base_url: str
    portfolio_id: int
    auth_header: str | None = None
    currency: str = "USD"
    timeout: float = 30.0
    client: httpx.Client | None = None


@dataclass
class ToolOutcome:
    """The result of one tool call, split by audience:
    - `content`: the JSON string fed back to the *model* (token-trimmed).
    - `artifact`/`kind`: the *full* structured result + a chart kind for the
      *frontend* to render. `kind` is None when the tool has no visualization.
    """

    content: str
    artifact: dict | None = None
    kind: str | None = None


class ToolError(Exception):
    """A tool could not produce data; surfaced to the model as an error result so
    it can say so honestly rather than the loop crashing."""


# One position change in a what-if scenario. At module scope so the nested tool
# schema below stays readable. Mirrors ScenarioEvaluator's mutation vocabulary;
# the engine validates and reports resolution, so this stays permissive.
_SCENARIO_CHANGE_SCHEMA = {
    "type": "object",
    "properties": {
        "action": {"type": "string", "enum": ["buy", "sell", "resize", "replace"]},
        "kind": {
            "type": "string",
            "enum": ["etf", "asset"],
            "description": "Instrument type: 'etf' for a fund, 'asset' for a direct stock.",
        },
        "ref": {
            "type": "string",
            "description": "Instrument by ticker/name/identifier (buy/sell/resize).",
        },
        "shares": {"type": "number", "description": "Share count (buy, or sell by shares)."},
        "value": {"type": "number", "description": "USD amount to buy (instead of shares)."},
        "fraction": {"type": "number", "description": "Fraction 0-1 to sell (0.5 = half)."},
        "all": {"type": "boolean", "description": "Sell the entire position."},
        "to_shares": {"type": "number", "description": "Resize target: share count."},
        "to_value": {"type": "number", "description": "Resize target: USD value."},
        "to_weight": {"type": "number", "description": "Resize target: weight 0-1."},
        "from_ref": {"type": "string", "description": "replace: instrument to sell."},
        "to_ref": {"type": "string", "description": "replace: instrument to buy."},
    },
    "required": ["action"],
    "additionalProperties": False,
}

# One real edit to the owner's portfolio (propose_portfolio_changes). Amounts are
# in the display currency; the engine resolves refs and converts.
_EDIT_SCHEMA = {
    "type": "object",
    "properties": {
        "action": {
            "type": "string",
            "enum": ["buy", "sell", "set", "edit", "remove"],
            "description": (
                "buy: add shares (or a `value`) to a position, opening it if new; "
                "sell: reduce by `shares`/`fraction` or `all`; set: correct the share "
                "count to `to_shares`/`to_value`; edit: fix the cost basis (`price`) "
                "or `purchase_date`; remove: delete the position."
            ),
        },
        "kind": {"type": "string", "enum": ["etf", "asset"], "description": "Optional type hint."},
        "ref": {"type": "string", "description": "Instrument by ticker, ISIN or name."},
        "shares": {"type": "number", "description": "buy/sell: number of shares."},
        "value": {"type": "number", "description": "buy: amount invested (display currency)."},
        "fraction": {"type": "number", "description": "sell: fraction 0-1 of the position."},
        "all": {"type": "boolean", "description": "sell: the whole position."},
        "to_shares": {"type": "number", "description": "set: the correct share count."},
        "to_value": {"type": "number", "description": "set: target position value."},
        "price": {
            "type": "number",
            "description": "buy/edit: price paid per share (display currency); buy defaults to the current price.",  # noqa: E501
        },
        "purchase_date": {"type": "string", "description": "buy/edit: YYYY-MM-DD."},
    },
    "required": ["action", "ref"],
    "additionalProperties": False,
}

# One market shock: a % price move applied to a stock, sector, or ETF.
_SHOCK_SCHEMA = {
    "type": "object",
    "properties": {
        "target": {
            "type": "string",
            "enum": ["security", "sector", "etf"],
            "description": "What moves: a single stock, a sector, or an ETF.",
        },
        "ref": {
            "type": "string",
            "description": "Stock/ETF by name/ticker/identifier, or the sector name.",
        },
        "pct": {"type": "number", "description": "Percent move: -15 = a 15% drop, 10 = +10%."},
    },
    "required": ["target", "ref", "pct"],
    "additionalProperties": False,
}


# get_performance look-back windows -> days (plus "ytd" and "max", computed).
_PERIOD_DAYS = {"1m": 31, "3m": 92, "6m": 183, "1y": 365, "3y": 1096, "5y": 1826, "10y": 3653}


# Tool catalogue. Descriptions matter — they are how the model decides *when* to
# call, so they spell out what each returns and when it is the right tool. Inputs
# are minimal: the portfolio is contextual, not a parameter.
TOOL_SPECS: list[ToolSpec] = [
    ToolSpec(
        name="get_blended_valuation",
        description=(
            "Look-through blended valuation for the portfolio: harmonic-mean P/E and "
            "P/B, weighted dividend yield, PEG, EV/EBITDA, ROE, margins, debt/equity, "
            "a per-sector breakdown, and coverage. Call for questions about valuation, "
            "how cheap/expensive the book is, multiples, or yield — none of which are "
            "in the snapshot."
        ),
        input_schema={"type": "object", "properties": {}, "additionalProperties": False},
    ),
    ToolSpec(
        name="get_risk_metrics",
        description=(
            "Returns-based risk for the portfolio as it stands now: annualized "
            "volatility and return, beta/correlation/R-squared vs MSCI ACWI, "
            "Sharpe/Sortino, max and current drawdown, and 1-day historical "
            "VaR/Expected Shortfall, per 1Y and 3Y window. Also returns risk "
            "attribution — each holding's share of total portfolio volatility "
            "(Euler/component contribution), its standalone vol and correlation to "
            "the book, whether it punches above its weight in risk (risk_to_weight), "
            "and the diversification ratio. Call for any question about risk, "
            "volatility, beta, drawdown, VaR, risk-adjusted return, or what is "
            "driving / concentrating the portfolio's risk."
        ),
        input_schema={"type": "object", "properties": {}, "additionalProperties": False},
    ),
    ToolSpec(
        name="list_holdings",
        description=(
            "Look-through holdings beyond the top names already in the snapshot. "
            "Optionally pass `query` (a case-insensitive name/identifier substring) to "
            "locate a specific company and its exact weight; otherwise returns the "
            "largest holdings by value. Use this to check whether, or how much of, a "
            "given company the portfolio holds through its ETFs."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "query": {
                    "type": "string",
                    "description": "Case-insensitive substring matched on name or identifier.",
                },
                "limit": {
                    "type": "integer",
                    "description": "Max rows to return (default 50, capped at 200).",
                },
            },
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="simulate_position_changes",
        description=(
            "Run a what-if scenario: apply buy/sell/resize/replace changes to a virtual "
            "copy of the portfolio and get back how exposure shifts (total value, sector "
            "and country weights, concentration, biggest holding movers). Nothing is "
            "saved. Translate the user's words into structured `changes`; for iterative "
            "edits ('now also sell X'), resend the full cumulative list. If a result has "
            "resolution entries with status 'ambiguous' or 'unknown', ask the user to "
            "clarify the instrument instead of guessing."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "changes": {
                    "type": "array",
                    "description": "Ordered position changes to apply to the portfolio.",
                    "items": _SCENARIO_CHANGE_SCHEMA,
                }
            },
            "required": ["changes"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="propose_portfolio_changes",
        description=(
            "Propose REAL edits to the owner's saved portfolio — recording a buy or "
            "sale they made, correcting a share count, fixing a cost basis or "
            "purchase date, or removing a position. Nothing is written: the app shows "
            "the owner a confirmation card with every change, and only their tap on "
            "Accept applies it. Use only when the owner asks to update/record/change "
            "their holdings (not for what-ifs — use simulate_position_changes for "
            "those). Put all requested edits in one call. If the result is "
            "`needs_clarification`, ask about the listed issues instead of guessing."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "changes": {
                    "type": "array",
                    "description": "The edits, applied in order.",
                    "items": _EDIT_SCHEMA,
                }
            },
            "required": ["changes"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="simulate_market_shock",
        description=(
            "Run a what-if market shock: apply instantaneous % price moves to "
            "individual stocks, sectors, or ETFs and get how the portfolio revalues "
            "(total value, sector/country exposure, concentration, biggest movers). "
            "Deterministic — 'if tech fell 15% today' — not a forecast, and nothing "
            "is saved. Optionally pass `changes` (buy/sell/resize/replace) to apply "
            "first, so the shock runs on an ADJUSTED portfolio — e.g. compare how a "
            "restructured book would weather the same shock. If a target is ambiguous "
            "or unknown, ask the user to clarify instead of guessing."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "shocks": {
                    "type": "array",
                    "description": "The price moves to apply.",
                    "items": _SHOCK_SCHEMA,
                },
                "changes": {
                    "type": "array",
                    "description": "Optional position changes applied BEFORE the shock (shock an adjusted portfolio).",  # noqa: E501
                    "items": _SCENARIO_CHANGE_SCHEMA,
                },
            },
            "required": ["shocks"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="get_performance",
        description=(
            "Price history for a single stock or ETF, by name/ticker, over a chosen "
            "`period` (default 1y; up to 10y or max). Returns total return, annualized "
            "return (windows >= 1y), annualized volatility and max drawdown, and renders "
            "a performance chart. Use when asked how a specific holding has performed, "
            "moved, or how volatile it has been historically."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "ref": {"type": "string", "description": "Stock or ETF by name/ticker/identifier."},
                "period": {
                    "type": "string",
                    "enum": list(_PERIOD_DAYS) + ["ytd", "max"],
                    "description": "Look-back window (default 1y).",
                },
            },
            "required": ["ref"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="get_fundamentals",
        description=(
            "Current valuation and fundamentals for ONE stock (or ETF), by name/ticker: "
            "trailing and forward P/E, P/B, PEG, EV/EBITDA, price/sales, dividend yield, "
            "ROE, profit margin, debt/equity, market cap, plus price, 52-week range, beta, "
            "trailing/forward EPS and revenue/earnings growth. Point-in-time values as of "
            "`as_of` (no P/E history). Use for 'what is X's P/E', 'is X expensive', or to "
            "compare a company's multiples. For the whole portfolio's blended multiples "
            "use get_blended_valuation instead. ETFs usually return price data only."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "ref": {"type": "string", "description": "Stock or ETF by name/ticker/identifier."}
            },
            "required": ["ref"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="compare_instruments",
        description=(
            "Compare 2-5 stocks or ETFs side by side: current valuation and quality "
            "(P/E, forward P/E, P/B, EV/EBITDA, dividend yield, margins, ROE, debt/equity, "
            "market cap, beta, growth) plus price performance over ONE shared `period` "
            "(return over the common window, annualized return, volatility, max drawdown). "
            "Renders a chart with all of them rebased to the same start. Use for 'compare "
            "X and Y', 'X vs Y', or 'which of these is cheaper / has grown faster'. Returns "
            "are in each listing's own currency."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "refs": {
                    "type": "array",
                    "items": {"type": "string"},
                    "minItems": 2,
                    "maxItems": 5,
                    "description": "Stocks/ETFs by name, ticker or identifier.",
                },
                "period": {
                    "type": "string",
                    "enum": list(_PERIOD_DAYS) + ["ytd", "max"],
                    "description": "Performance window (default 1y).",
                },
            },
            "required": ["refs"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="get_stock_insights",
        description=(
            "Context for 1-5 stocks beyond raw numbers: (1) valuation vs. the stock's OWN "
            "history — P/E, P/S, P/FCF now vs. its median and percentile over up to 10 "
            "years (multiples on last reported fiscal year); (2) rule-based developments "
            "and warning signs — margin trend, growth acceleration/slowdown, cash "
            "conversion, dilution vs buybacks, leverage, earnings-estimate streaks; "
            "(3) percentile ranks vs. sector/industry peers for P/E, margins, ROE, "
            "growth, leverage, yield. Use for 'is X expensive', 'what stands out about X', "
            "'how does X compare to its industry', or before judging a comparison."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "refs": {
                    "type": "array",
                    "items": {"type": "string"},
                    "minItems": 1,
                    "maxItems": 5,
                    "description": "Stocks by name/ticker/identifier.",
                },
            },
            "required": ["refs"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="get_financials",
        description=(
            "A company's reported financials over time: revenue, gross/operating/net "
            "income, EBITDA, R&D, diluted EPS, operating cash flow, capex, free cash flow, "
            "dividends, buybacks, assets, liabilities, equity, cash and debt — with "
            "engine-computed margins, YoY growth, ROE, debt/equity, multi-year CAGRs, and "
            "recent EPS vs analyst estimates. Annual data comes from SEC EDGAR filings "
            "when the company files with the SEC (up to 15 years, official), otherwise "
            "Yahoo (~4 years); quarterly is ~5 quarters. Renders a chart. Use to look into "
            "a company's fundamentals, growth, profitability, cash generation or balance "
            "sheet; call once per company to compare financials."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "ref": {"type": "string", "description": "Company by name/ticker/identifier."},
                "frequency": {
                    "type": "string",
                    "enum": ["annual", "quarterly"],
                    "description": "Default annual.",
                },
                "periods": {
                    "type": "integer",
                    "description": "How many periods (default 5, max 15; quarterly ~5 available).",
                },
            },
            "required": ["ref"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="get_etf_holdings",
        description=(
            "An ETF's largest constituents by weight (its latest holdings). Use to "
            "see what is inside an ETF the user holds or asks about."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "ref": {"type": "string", "description": "ETF by name or ticker."},
                "limit": {"type": "integer", "description": "How many holdings (default 20)."},
            },
            "required": ["ref"],
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="project_wealth",
        description=(
            "Monte Carlo wealth projection: simulate how the portfolio could grow "
            "over time and the probability of reaching a target. Renders a fan chart "
            "(p10–p90 band, median path) with the goal line. Volatility is taken from "
            "the portfolio's own return history; expected return defaults to a "
            "conservative 7% unless the user gives one. Use for 'will I reach €X by "
            "year Y', 'how much could this be worth in N years', retirement/goal "
            "questions, or the effect of saving €X/month. With a monthly contribution "
            "the result also splits total capital invested from projected growth, so you "
            "can say how much is money paid in versus returns. Hypotheticals are "
            "built in: `lump_sum` (a windfall invested at the start), `start_value` (0 "
            "for a savings plan alone), `changes` (the portfolio after buys/sells, e.g. "
            "the windfall split 80/20), or `mix` (a standalone allocation) — each "
            "projected with that allocation's own volatility; `use_historical_return` "
            "lets the engine supply the allocation's historic return. Never blend "
            "returns yourself. Prefer the household's "
            "known goal, time horizon, and savings rate when set; state the assumptions "
            "you used. This is a projection under assumptions, not a guarantee — frame "
            "it as clarity, not advice."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "goal": {
                    "type": "number",
                    "description": "Target wealth amount in the display currency (optional).",
                },
                "target_year": {
                    "type": "integer",
                    "description": "Calendar year to project to (e.g. 2045); alternative to `years`.",  # noqa: E501
                },
                "years": {
                    "type": "number",
                    "description": "Horizon length in years. Used if `target_year` is absent.",
                },
                "monthly_contribution": {
                    "type": "number",
                    "description": "Recurring monthly savings added over the horizon (optional).",
                },
                "expected_return": {
                    "type": "number",
                    "description": "Annual expected return as a decimal (e.g. 0.07). Omit to use the conservative 7% default.",  # noqa: E501
                },
                "use_historical_return": {
                    "type": "boolean",
                    "description": "Use the projected allocation's own annualized return over up to 10 years (computed by the engine) instead of expected_return.",  # noqa: E501
                },
                "lump_sum": {
                    "type": "number",
                    "description": "One-off amount invested at the start, on top of the starting value (display currency).",  # noqa: E501
                },
                "start_value": {
                    "type": "number",
                    "description": "Override the starting value (display currency); 0 = project a savings plan on its own.",  # noqa: E501
                },
                "changes": {
                    "type": "array",
                    "description": "Project the saved portfolio AFTER these hypothetical changes (e.g. buy value 320000 of MSCI World). Volatility then comes from the changed allocation.",  # noqa: E501
                    "items": _SCENARIO_CHANGE_SCHEMA,
                },
                "mix": {
                    "type": "array",
                    "description": "Project a standalone allocation instead of the portfolio, e.g. a savings plan 80% MSCI World / 20% NASDAQ-100. Weights sum to 1.",  # noqa: E501
                    "items": {
                        "type": "object",
                        "properties": {
                            "ref": {"type": "string", "description": "ETF/stock name or ticker."},
                            "weight": {"type": "number", "description": "Weight 0-1."},
                        },
                        "required": ["ref", "weight"],
                        "additionalProperties": False,
                    },
                },
            },
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="get_return_breakdown",
        description=(
            "What drove the portfolio's return over a period: each holding's "
            "contribution in percentage points, split into price, dividends and "
            "currency effects, plus the totals and the MSCI ACWI return over the same "
            "window for comparison. Renders a chart. Use for 'why is my portfolio up/"
            "down this year', 'what drove my return', 'how much did currency cost me', "
            "or 'did I beat the market'. Default period: year to date. Describe "
            "contributions in money amounts (e.g. '+€9,200 from MSCI World'), not in "
            "percentage points."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "period": {
                    "type": "string",
                    "enum": ["ytd", "1m", "3m", "6m", "1y", "3y", "5y"],
                    "description": "Window (default ytd).",
                }
            },
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="get_correlations",
        description=(
            "How closely instruments move together (correlation of weekly returns over "
            "3 years), with near-duplicate pairs (correlation >= 0.95) and, for ETF "
            "pairs, how much of their holdings overlap. Without `refs` it covers the "
            "portfolio's own holdings; with `refs` any 2-12 stocks/ETFs (e.g. to check "
            "whether a fund would add diversification). Renders a heatmap. Use for "
            "'are any of my ETFs redundant', 'how diversified are these', 'is X "
            "basically the same as Y'."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "refs": {
                    "type": "array",
                    "items": {"type": "string"},
                    "maxItems": 12,
                    "description": "Instruments to compare; omit for the portfolio's holdings.",
                }
            },
            "additionalProperties": False,
        },
    ),
    ToolSpec(
        name="remember_about_household",
        description=(
            "Save durable facts about the owner so you recall them next session — "
            "goals, risk tolerance, time horizon, constraints, or preferences. Use "
            "it when the owner states something worth remembering; do not record "
            "passing details. Pass a blank value to forget a fact."
        ),
        input_schema={
            "type": "object",
            "properties": {
                "facts": {
                    "type": "object",
                    "description": "Key→value facts, e.g. {\"goal\": \"retire by 2045\", \"risk_tolerance\": \"moderate\"}.",  # noqa: E501
                    "additionalProperties": {"type": "string"},
                }
            },
            "required": ["facts"],
            "additionalProperties": False,
        },
    ),
]


def execute_tool(name: str, tool_input: dict, ctx: ToolContext) -> ToolOutcome:
    """Run one tool call. Returns a ToolOutcome: a trimmed JSON string for the
    model plus, when the tool has a visualization, the full artifact + chart kind
    for the frontend.

    Never raises into the loop: failures (unknown tool, engine down, HTTP error)
    come back as `{"error": ...}` content so the model can narrate the gap.
    """
    if isinstance(tool_input, dict) and "_invalid_arguments" in tool_input:
        message = "tool arguments were not valid JSON (likely cut off); retry with shorter ones"
        return ToolOutcome(json.dumps({"error": message}))
    try:
        model_result, artifact, kind = _dispatch(name, tool_input or {}, ctx)
    except ToolError as exc:
        return ToolOutcome(json.dumps({"error": str(exc)}))
    except httpx.HTTPError as exc:
        return ToolOutcome(json.dumps({"error": f"could not reach the engine: {exc}"}))
    except Exception as exc:  # noqa: BLE001 — bad arguments etc.: let the model recover
        return ToolOutcome(json.dumps({"error": f"tool failed: {type(exc).__name__}: {exc}"}))
    return ToolOutcome(json.dumps(model_result, default=str), artifact=artifact, kind=kind)


def _dispatch(
    name: str, tool_input: dict, ctx: ToolContext
) -> tuple[dict, dict | None, str | None]:
    # Returns (model_result, artifact, kind). For risk/valuation the artifact data
    # is None: the frontend embeds the existing section components (which fetch the
    # real portfolio by id), so only the `kind` signal is needed, not the data.
    if name == "get_blended_valuation":
        return _trim_valuation(_request(ctx, "valuation")), None, "valuation"
    if name == "get_risk_metrics":
        return _trim_risk(_request(ctx, "risk")), None, "risk"
    if name == "list_holdings":
        return _list_holdings(ctx, tool_input), None, None
    if name == "simulate_position_changes":
        return _simulate_position_changes(ctx, tool_input)
    if name == "propose_portfolio_changes":
        return _propose_portfolio_changes(ctx, tool_input)
    if name == "simulate_market_shock":
        return _simulate_market_shock(ctx, tool_input)
    if name == "get_performance":
        return _get_performance(ctx, tool_input)
    if name == "get_fundamentals":
        return _get_fundamentals(ctx, tool_input)
    if name == "compare_instruments":
        return _compare_instruments(ctx, tool_input)
    if name == "get_financials":
        return _get_financials(ctx, tool_input)
    if name == "get_stock_insights":
        return _get_stock_insights(ctx, tool_input)
    if name == "get_etf_holdings":
        return _get_etf_holdings(ctx, tool_input)
    if name == "project_wealth":
        return _project_wealth(ctx, tool_input)
    if name == "get_return_breakdown":
        return _get_return_breakdown(ctx, tool_input)
    if name == "get_correlations":
        return _get_correlations(ctx, tool_input)
    if name == "remember_about_household":
        return _remember_about_household(ctx, tool_input)
    raise ToolError(f"unknown tool: {name}")


def _get_return_breakdown(
    ctx: ToolContext, tool_input: dict
) -> tuple[dict, dict | None, str | None]:
    period = str(tool_input.get("period") or "ytd").lower()
    params = {"currency": ctx.currency, "from": _period_start(period).isoformat()}
    data = _request(ctx, "contribution", params=params)
    if not isinstance(data, dict) or not data.get("positions"):
        return data, None, None
    # The model gets totals, effects, benchmark and the top movers; the chart all.
    # Amounts (display currency) read better than percentage points; pp stay for
    # the share of the return.
    keys = ("name", "ticker", "total", "price", "dividends", "currency", "total_pp", "return_pct")
    summary = {k: data.get(k) for k in ("currency", "from", "to", "capital", "gain", "return_pct",
                                         "effects", "benchmark", "uncovered", "method")}
    summary["positions"] = [{k: p.get(k) for k in keys} for p in data["positions"][:10]]
    return summary, data, "return_breakdown"


def _get_correlations(ctx: ToolContext, tool_input: dict) -> tuple[dict, dict | None, str | None]:
    refs = [str(r).strip() for r in tool_input.get("refs") or [] if str(r).strip()]
    params = {"refs": ",".join(refs)} if refs else None
    data = _request(ctx, "correlation", params=params)
    if not isinstance(data, dict) or data.get("status") != "ok":
        return data, None, None
    # Pairs carry the story; the matrix is for the heatmap only.
    summary = {
        "basis": data.get("basis"),
        "near_duplicates": data.get("near_duplicates"),
        "pairs": (data.get("pairs") or [])[:15],
        "unresolved": data.get("unresolved"),
    }
    return summary, data, "correlation"


def _remember_about_household(
    ctx: ToolContext, tool_input: dict
) -> tuple[dict, dict | None, str | None]:
    facts = tool_input.get("facts")
    if not isinstance(facts, dict) or not facts:
        raise ToolError("provide `facts` as a non-empty object of key→value")
    return _post(ctx, "household_memory", {"facts": facts}), None, None


def _get_performance(ctx: ToolContext, tool_input: dict) -> tuple[dict, dict | None, str | None]:
    ref = str(tool_input.get("ref") or "").strip()
    if not ref:
        raise ToolError("provide an instrument `ref` (a stock or ETF name/ticker)")

    params = {"ref": ref}
    period = str(tool_input.get("period") or "").strip().lower()
    if period and period != "1y":  # Core defaults to one year
        params["from"] = _period_start(period).isoformat()

    data = _request(ctx, "instrument_performance", params=params)
    if not isinstance(data, dict) or data.get("status") != "resolved":
        return data, None, None  # ambiguous / unknown / no_data: model narrates, no chart

    # Model gets the summary (returns, risk, period); the chart gets the full series.
    keys = ("name", "ticker", "type", "status", "return_pct", "annualized_return",
            "annualized_volatility", "max_drawdown", "start_price", "end_price",
            "first_date", "last_date")
    summary = {k: data.get(k) for k in keys}
    return summary, data, "performance"


def _period_start(period: str, today: date | None = None) -> date:
    today = today or date.today()
    if period == "ytd":
        return date(today.year, 1, 1)
    if period == "max":
        return date(1980, 1, 1)
    if period not in _PERIOD_DAYS:
        raise ToolError(f"unknown period '{period}' (use {', '.join(_PERIOD_DAYS)}, ytd, max)")
    return today - timedelta(days=_PERIOD_DAYS[period])


def _get_fundamentals(ctx: ToolContext, tool_input: dict) -> tuple[dict, dict | None, str | None]:
    ref = str(tool_input.get("ref") or "").strip()
    if not ref:
        raise ToolError("provide an instrument `ref` (a stock or ETF name/ticker)")
    # Compact already (a few dozen scalars) — the model gets it whole, no chart.
    return _request(ctx, "instrument_fundamentals", params={"ref": ref}), None, None


def _compare_instruments(
    ctx: ToolContext, tool_input: dict
) -> tuple[dict, dict | None, str | None]:
    refs = [str(r).strip() for r in (tool_input.get("refs") or []) if str(r).strip()]
    if not 2 <= len(refs) <= 5:
        raise ToolError("provide 2-5 instrument `refs` to compare")

    params: dict = {"refs": ",".join(refs)}
    period = str(tool_input.get("period") or "").strip().lower()
    if period and period != "1y":
        params["from"] = _period_start(period).isoformat()

    data = _request(ctx, "instrument_comparison", params=params)
    if not isinstance(data, dict) or not data.get("instruments"):
        return data, None, None
    # The model gets every number but no chart points; the chart gets both.
    summary = {k: v for k, v in data.items() if k != "chart"}
    return summary, data, "comparison"


def _get_financials(ctx: ToolContext, tool_input: dict) -> tuple[dict, dict | None, str | None]:
    ref = str(tool_input.get("ref") or "").strip()
    if not ref:
        raise ToolError("provide a company `ref` (name or ticker)")

    params: dict = {"ref": ref}
    if tool_input.get("frequency"):
        params["frequency"] = tool_input["frequency"]
    if tool_input.get("periods"):
        params["periods"] = tool_input["periods"]

    data = _request(ctx, "instrument_financials", params=params)
    if not isinstance(data, dict) or data.get("status") != "resolved":
        return data, None, None
    # Drop nulls for the model (sparse line items cost tokens, say nothing).
    compact = dict(data)
    for key in ("periods", "ratios"):
        compact[key] = [{k: v for k, v in row.items() if v is not None}
                        for row in data.get(key) or []]
    return compact, data, "financials"


def _get_stock_insights(
    ctx: ToolContext, tool_input: dict
) -> tuple[dict, dict | None, str | None]:
    refs = [str(r).strip() for r in tool_input.get("refs") or [] if str(r).strip()]
    if not 1 <= len(refs) <= 5:
        raise ToolError("provide 1-5 stock `refs`")
    data = _request(ctx, "instrument_insights", params={"refs": ",".join(refs)})
    if not isinstance(data, dict):
        return data, None, None
    # The model gets stats, not the monthly series (that's for charts).
    compact = dict(data)
    compact["instruments"] = []
    for x in data.get("instruments") or []:
        x = dict(x)
        if isinstance(x.get("valuation"), dict):
            x["valuation"] = {k: v for k, v in x["valuation"].items() if k != "series"}
        compact["instruments"].append(x)
    return compact, None, None


def _get_etf_holdings(ctx: ToolContext, tool_input: dict) -> tuple[dict, dict | None, str | None]:
    ref = str(tool_input.get("ref") or "").strip()
    if not ref:
        raise ToolError("provide an ETF `ref` (name or ticker)")

    params = {"ref": ref}
    if tool_input.get("limit"):
        params["limit"] = tool_input["limit"]
    data = _request(ctx, "etf_top_holdings", params=params)
    if not isinstance(data, dict) or data.get("status") != "resolved":
        return data, None, None

    holdings = data.get("holdings") or []
    summary = {
        "name": data.get("name"),
        "ticker": data.get("ticker"),
        "as_of": data.get("as_of"),
        "total_holdings": data.get("total_holdings"),
        "top": [{"name": h.get("name"), "weight": h.get("weight")} for h in holdings[:10]],
    }
    return summary, data, "etf_holdings"


def _project_wealth(ctx: ToolContext, tool_input: dict) -> tuple[dict, dict | None, str | None]:
    # Core converts the starting value into this display currency; the user speaks
    # (and the goal is given) in it too, so the whole projection stays consistent.
    body: dict = {"currency": ctx.currency}
    keys = ("goal", "target_year", "years", "monthly_contribution", "expected_return",
            "lump_sum", "start_value", "changes", "mix")
    for key in keys:
        val = tool_input.get(key)
        if val is not None and val != []:
            body[key] = val
    if tool_input.get("use_historical_return"):
        body["expected_return"] = "historical"

    data = _post(ctx, "projection", body)
    if isinstance(data, dict) and data.get("status") == "needs_clarification":
        return data, None, None
    if not isinstance(data, dict):
        return data, None, None

    # The model gets the headline numbers (terminal percentiles, goal probability,
    # assumptions); the full percentile fan goes to the chart only.
    summary = {
        "currency": data.get("currency"),
        "horizon_years": data.get("horizon_years"),
        "starting_value": data.get("starting_value"),
        "monthly_contribution": data.get("monthly_contribution"),
        # How much capital is actually put in vs. projected growth on top of it.
        "total_invested": data.get("total_invested"),
        "total_contributions": data.get("total_contributions"),
        "goal": data.get("goal"),
        "probability_of_goal": data.get("probability_of_goal"),
        "terminal": data.get("terminal"),
        "assumption": data.get("assumption"),
    }
    return summary, data, "wealth_projection"


def _simulate_position_changes(
    ctx: ToolContext, tool_input: dict
) -> tuple[dict, dict | None, str | None]:
    changes = tool_input.get("changes") or []
    if not isinstance(changes, list) or not changes:
        raise ToolError("provide a non-empty `changes` list")

    result = _post(ctx, "scenario", {"mutations": changes, "currency": ctx.currency})
    if not isinstance(result, dict):
        return result, None, None
    # The diff is self-contained (totals, position edits, sector/country deltas,
    # concentration, top movers) — it serves both the model and the chart. The
    # full base/scenario look-through (~1500 securities each) is dropped: neither
    # the narration nor the visualization needs it.
    trimmed = {
        "currency": result.get("currency"),
        "diff": result.get("diff"),
        "resolution": result.get("resolution"),
    }
    return trimmed, trimmed, "scenario_diff"


def _propose_portfolio_changes(
    ctx: ToolContext, tool_input: dict
) -> tuple[dict, dict | None, str | None]:
    changes = tool_input.get("changes") or []
    if not isinstance(changes, list) or not changes:
        raise ToolError("provide a non-empty `changes` list")

    result = _post(ctx, "change_proposals", {"changes": changes, "currency": ctx.currency})
    if not isinstance(result, dict) or result.get("status") != "proposed":
        return result, None, None  # issues for the model to clarify; no card
    proposal = result.get("proposal") or {}
    summary = {
        "status": "awaiting_confirmation",
        "note": (
            "Nothing has been changed yet. The owner sees a card with these edits (in "
            "their currency; prices you passed were converted) and must tap Accept to "
            "apply them. Briefly say what is staged and ask them to review the card."
        ),
        "operations": [
            {k: op.get(k) for k in ("op", "name", "ticker", "shares_before", "shares_after")}
            for op in proposal.get("operations") or []
        ],
    }
    return summary, {**proposal, "currency": ctx.currency}, "portfolio_changes"


def _simulate_market_shock(
    ctx: ToolContext, tool_input: dict
) -> tuple[dict, dict | None, str | None]:
    shocks = tool_input.get("shocks") or []
    if not isinstance(shocks, list) or not shocks:
        raise ToolError("provide a non-empty `shocks` list")

    body = {"shocks": shocks, "currency": ctx.currency}
    changes = tool_input.get("changes")
    if isinstance(changes, list) and changes:
        body["changes"] = changes  # shock an adjusted portfolio (changes applied first)
    result = _post(ctx, "shock", body)
    if not isinstance(result, dict):
        return result, None, None
    # Same diff shape as a position scenario, plus per-position returns — reuses
    # the scenario_diff chart (which renders position_returns when present).
    trimmed = {
        "currency": result.get("currency"),
        "diff": result.get("diff"),
        "position_returns": result.get("position_returns"),
        "resolution": result.get("resolution"),
    }
    return trimmed, trimmed, "scenario_diff"


# The engine's read endpoints serve the UI too, so they return chart/detail
# payloads the model never narrates. These trims keep the *tool result* compact —
# the dominant per-turn token cost, since results sit in context for the final
# generation — without changing what Core returns.


def _trim_risk(data: dict) -> dict:
    # Drop the chart block (Monte-Carlo cloud, frontier curve, underwater series,
    # return distribution, correlation heatmap): thousands of points vs. the
    # handful of scalar metrics the model actually cites.
    if isinstance(data, dict):
        data.pop("charts", None)
        # Keep the risk-attribution summary and the top contributors (the long
        # tail of sub-1% names adds tokens without changing the narrative).
        attr = data.get("attribution")
        if isinstance(attr, dict) and isinstance(attr.get("positions"), list):
            attr["positions"] = attr["positions"][:10]
    return data


def _trim_valuation(data: dict) -> dict:
    # Keep blended + per-sector metrics; drop each sector's nested holding list and
    # the unresolved-ticker sample (UI detail, not narrated).
    if not isinstance(data, dict):
        return data
    for sector in data.get("sector_breakdown") or []:
        if isinstance(sector, dict):
            sector.pop("securities", None)
    if isinstance(data.get("universe"), dict):
        data["universe"].pop("unresolved_sample", None)
    return data


def _list_holdings(ctx: ToolContext, tool_input: dict) -> dict:
    snapshot = _request(ctx, "snapshot")
    securities = snapshot.get("look_through", {}).get("securities", [])  # sorted by value desc

    query = str(tool_input.get("query") or "").strip().lower()
    if query:
        securities = [
            s
            for s in securities
            if query in str(s.get("name", "")).lower()
            or query in str(s.get("identifier", "")).lower()
        ]

    limit = tool_input.get("limit") or 50
    try:
        limit = max(1, min(int(limit), 200))
    except (TypeError, ValueError):
        limit = 50

    fields = ("identifier", "name", "sector", "country", "value", "weight")
    rows = [{k: s.get(k) for k in fields} for s in securities[:limit]]
    return {"total_matched": len(securities), "returned": len(rows), "holdings": rows}


def _headers(ctx: ToolContext) -> dict:
    # Ask for JSON explicitly so Core never content-negotiates us into an HTML path.
    headers = {"Accept": "application/json"}
    if ctx.auth_header:
        headers["Authorization"] = ctx.auth_header
    return headers


def _check_status(response: httpx.Response, path: str) -> None:
    # Core returns 503 when an analytical dependency is unavailable, and 401 when
    # the forwarded credential is rejected — translate both into honest tool
    # errors rather than a raw HTTP failure that reads as "engine unreachable".
    if response.status_code == 503:
        raise ToolError(f"the engine could not compute '{path}' right now (upstream unavailable)")
    if response.status_code == 401:
        raise ToolError(f"not authorized to read '{path}' from the engine (credential rejected)")


def _request(ctx: ToolContext, path: str, params: dict | None = None) -> dict:
    url = f"{ctx.core_base_url}/api/v1/portfolios/{ctx.portfolio_id}/{path}"
    headers = _headers(ctx)

    if ctx.client is not None:
        response = ctx.client.get(url, headers=headers, params=params)
    else:
        with httpx.Client(timeout=ctx.timeout) as client:
            response = client.get(url, headers=headers, params=params)

    _check_status(response, path)
    response.raise_for_status()
    return response.json()


def _post(ctx: ToolContext, path: str, payload: dict) -> dict:
    url = f"{ctx.core_base_url}/api/v1/portfolios/{ctx.portfolio_id}/{path}"
    headers = _headers(ctx)

    if ctx.client is not None:
        response = ctx.client.post(url, headers=headers, json=payload)
    else:
        with httpx.Client(timeout=ctx.timeout) as client:
            response = client.post(url, headers=headers, json=payload)

    _check_status(response, path)
    response.raise_for_status()
    return response.json()
