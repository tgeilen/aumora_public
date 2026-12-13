"""Persistent store for per-ticker fundamentals in the shared Postgres DB.

Uses the same connection config as Rails (individual env vars in dev,
DATABASE_URL in production). Python owns writes to this table; Rails never
reads it directly.

status column:
  'ok'        — fundamentals were fetched and at least one field has data
  'not_found' — ticker was attempted but Yahoo returned nothing (404/empty)
                entries expire after NOT_FOUND_TTL_DAYS and get retried
"""

from datetime import UTC, datetime, timedelta

import psycopg2.extras

from ..enrichment.base import Fundamentals
from . import _connect

NOT_FOUND_TTL_DAYS = 7


def get_many(tickers: list[str], source: str = "yahoo_finance") -> dict[str, Fundamentals]:
    """Return fundamentals for tickers with status='ok'. Never returns not_found entries —
    callers get real data or nothing."""
    if not tickers:
        return {}
    with _connect() as conn, conn.cursor(cursor_factory=psycopg2.extras.DictCursor) as cur:
        cur.execute(
            """
            SELECT ticker, trailing_pe, forward_pe, price_to_book, peg_ratio,
                   ev_to_ebitda, dividend_yield, return_on_equity, profit_margin,
                   debt_to_equity, market_cap, revenue_growth, operating_margin,
                   sector, industry
            FROM asset_fundamentals
            WHERE ticker = ANY(%s) AND source = %s AND status = 'ok'
            """,
            (tickers, source),
        )
        return {
            row["ticker"]: Fundamentals(
                ticker=row["ticker"],
                trailing_pe=row["trailing_pe"],
                forward_pe=row["forward_pe"],
                price_to_book=row["price_to_book"],
                peg_ratio=row["peg_ratio"],
                ev_to_ebitda=row["ev_to_ebitda"],
                dividend_yield=row["dividend_yield"],
                return_on_equity=row["return_on_equity"],
                profit_margin=row["profit_margin"],
                debt_to_equity=row["debt_to_equity"],
                market_cap=row["market_cap"],
                revenue_growth=row["revenue_growth"],
                operating_margin=row["operating_margin"],
                sector=row["sector"],
                industry=row["industry"],
            )
            for row in cur.fetchall()
        }


def get_attempted_tickers(tickers: list[str], source: str = "yahoo_finance") -> set[str]:
    """Return the subset of tickers that have already been attempted (any status),
    excluding not_found entries older than NOT_FOUND_TTL_DAYS (so they get retried)."""
    if not tickers:
        return set()
    cutoff = datetime.now(UTC) - timedelta(days=NOT_FOUND_TTL_DAYS)
    with _connect() as conn, conn.cursor() as cur:
        cur.execute(
            """
            SELECT ticker FROM asset_fundamentals
            WHERE ticker = ANY(%s) AND source = %s
              AND (status = 'ok' OR (status = 'not_found' AND fetched_at > %s))
            """,
            (tickers, source, cutoff),
        )
        return {row[0] for row in cur.fetchall()}


def upsert_many(fundamentals: dict[str, Fundamentals], source: str = "yahoo_finance") -> None:
    if not fundamentals:
        return
    now = datetime.now(UTC)
    rows = [
        (
            f.ticker, source, "ok",
            f.trailing_pe, f.forward_pe, f.price_to_book, f.peg_ratio,
            f.ev_to_ebitda, f.dividend_yield, f.return_on_equity, f.profit_margin,
            f.debt_to_equity, f.market_cap, f.revenue_growth, f.operating_margin,
            f.sector, f.industry,
            now, now, now,
        )
        for f in fundamentals.values()
    ]
    with _connect() as conn, conn.cursor() as cur:
        psycopg2.extras.execute_values(
            cur,
            """
            INSERT INTO asset_fundamentals
                (ticker, source, status,
                 trailing_pe, forward_pe, price_to_book, peg_ratio,
                 ev_to_ebitda, dividend_yield, return_on_equity, profit_margin,
                 debt_to_equity, market_cap, revenue_growth, operating_margin,
                 sector, industry,
                 fetched_at, created_at, updated_at)
            VALUES %s
            ON CONFLICT (ticker, source) DO UPDATE SET
                status           = EXCLUDED.status,
                trailing_pe      = EXCLUDED.trailing_pe,
                forward_pe       = EXCLUDED.forward_pe,
                price_to_book    = EXCLUDED.price_to_book,
                peg_ratio        = EXCLUDED.peg_ratio,
                ev_to_ebitda     = EXCLUDED.ev_to_ebitda,
                dividend_yield   = EXCLUDED.dividend_yield,
                return_on_equity = EXCLUDED.return_on_equity,
                profit_margin    = EXCLUDED.profit_margin,
                debt_to_equity   = EXCLUDED.debt_to_equity,
                market_cap       = EXCLUDED.market_cap,
                revenue_growth   = EXCLUDED.revenue_growth,
                operating_margin = EXCLUDED.operating_margin,
                -- labels survive a fetch that didn't return them
                sector           = COALESCE(EXCLUDED.sector, asset_fundamentals.sector),
                industry         = COALESCE(EXCLUDED.industry, asset_fundamentals.industry),
                fetched_at       = EXCLUDED.fetched_at,
                updated_at       = EXCLUDED.updated_at
            """,
            rows,
        )
        conn.commit()


def upsert_not_found(tickers: list[str], source: str = "yahoo_finance") -> None:
    """Cache tickers that Yahoo couldn't resolve. They won't be retried until
    NOT_FOUND_TTL_DAYS have passed."""
    if not tickers:
        return
    now = datetime.now(UTC)
    rows = [(t, source, "not_found", now, now, now) for t in tickers]
    with _connect() as conn, conn.cursor() as cur:
        psycopg2.extras.execute_values(
            cur,
            """
            INSERT INTO asset_fundamentals
                (ticker, source, status, fetched_at, created_at, updated_at)
            VALUES %s
            ON CONFLICT (ticker, source) DO UPDATE SET
                status     = EXCLUDED.status,
                fetched_at = EXCLUDED.fetched_at,
                updated_at = EXCLUDED.updated_at
            """,
            rows,
        )
        conn.commit()


def get_one_with_timestamp(
    ticker: str, source: str = "yahoo_finance"
) -> tuple[Fundamentals, datetime] | None:
    """One ticker's cached fundamentals plus when they were fetched (status='ok'
    only) — lets the single-instrument lookup say how old a cached value is."""
    with _connect() as conn, conn.cursor(cursor_factory=psycopg2.extras.DictCursor) as cur:
        cur.execute(
            """
            SELECT ticker, trailing_pe, forward_pe, price_to_book, peg_ratio,
                   ev_to_ebitda, dividend_yield, return_on_equity, profit_margin,
                   debt_to_equity, market_cap, revenue_growth, operating_margin,
                   sector, industry, fetched_at
            FROM asset_fundamentals
            WHERE ticker = %s AND source = %s AND status = 'ok'
            """,
            (ticker, source),
        )
        row = cur.fetchone()
    if not row:
        return None
    fields = {k: row[k] for k in (
        "trailing_pe", "forward_pe", "price_to_book", "peg_ratio", "ev_to_ebitda",
        "dividend_yield", "return_on_equity", "profit_margin", "debt_to_equity", "market_cap",
        "revenue_growth", "operating_margin", "sector", "industry",
    )}
    return Fundamentals(ticker=row["ticker"], **fields), row["fetched_at"]


# Metrics the peer percentiles rank (all columns of asset_fundamentals).
PEER_METRICS = (
    "trailing_pe", "forward_pe", "price_to_book", "ev_to_ebitda", "dividend_yield",
    "return_on_equity", "profit_margin", "operating_margin", "revenue_growth",
    "debt_to_equity", "market_cap",
)


def peer_rows(sector: str, max_age_days: int = 120, source: str = "yahoo_finance") -> list[dict]:
    """Cached fundamentals of every stock in one Yahoo sector (fresh rows only),
    the universe for industry averages and percentile ranks."""
    cutoff = datetime.now(UTC) - timedelta(days=max_age_days)
    with _connect() as conn, conn.cursor(cursor_factory=psycopg2.extras.DictCursor) as cur:
        cur.execute(
            f"""
            SELECT ticker, industry, {", ".join(PEER_METRICS)}
            FROM asset_fundamentals
            WHERE sector = %s AND source = %s AND status = 'ok' AND fetched_at > %s
            """,
            (sector, source, cutoff),
        )
        rows = [dict(row) for row in cur.fetchall()]
    # One company can be cached under several listings (AAPL, 0R2V.L): same
    # ratios, so key on them and keep one row per company.
    seen, unique = set(), []
    for r in rows:
        key = tuple(
            round(r[m], 3) if r.get(m) is not None else None
            for m in ("trailing_pe", "price_to_book", "profit_margin", "return_on_equity")
        )
        if any(v is not None for v in key) and key in seen:
            continue
        seen.add(key)
        unique.append(r)
    return unique


def tickers_missing_sector(limit: int, source: str = "yahoo_finance") -> list[str]:
    """Cached tickers fetched before sector labels were stored (backfill input)."""
    with _connect() as conn, conn.cursor() as cur:
        cur.execute(
            """
            SELECT ticker FROM asset_fundamentals
            WHERE source = %s AND status = 'ok' AND sector IS NULL
            ORDER BY market_cap DESC NULLS LAST
            LIMIT %s
            """,
            (source, limit),
        )
        return [row[0] for row in cur.fetchall()]
