"""Persistent store for identifier → Yahoo ticker / ISIN mappings.

Written by the analytical service after name-based resolution; read back by
the resolver on every enrichment call. Rails never writes to this table.
"""

from datetime import UTC, datetime

import psycopg2.extras

from . import _connect


def get_yahoo_ticker(identifier: str) -> str | None:
    with _connect() as conn, conn.cursor() as cur:
        cur.execute(
            "SELECT yahoo_ticker FROM asset_identifier_mappings WHERE identifier = %s",
            (identifier,),
        )
        row = cur.fetchone()
        return row[0] if row and row[0] else None


def get_many(identifiers: list[str]) -> dict[str, dict]:
    """Returns {identifier: {yahoo_ticker, isin, matched_name, similarity_score}}."""
    if not identifiers:
        return {}
    with _connect() as conn, conn.cursor(cursor_factory=psycopg2.extras.DictCursor) as cur:
        cur.execute(
            """
            SELECT identifier, yahoo_ticker, isin, matched_name, similarity_score
            FROM asset_identifier_mappings
            WHERE identifier = ANY(%s)
            """,
            (identifiers,),
        )
        return {row["identifier"]: dict(row) for row in cur.fetchall()}


def upsert_many(mappings: list[dict]) -> None:
    """mappings: list of {identifier, yahoo_ticker, isin, matched_name, similarity_score}."""
    if not mappings:
        return
    now = datetime.now(UTC)
    rows = [
        (
            m["identifier"],
            m.get("yahoo_ticker"),
            m.get("isin"),
            m.get("matched_name"),
            m.get("similarity_score"),
            "yahoo_search",
            now,
            now,
        )
        for m in mappings
    ]
    with _connect() as conn, conn.cursor() as cur:
        psycopg2.extras.execute_values(
            cur,
            """
            INSERT INTO asset_identifier_mappings
                (identifier, yahoo_ticker, isin, matched_name, similarity_score,
                 source, created_at, updated_at)
            VALUES %s
            ON CONFLICT (identifier) DO UPDATE SET
                yahoo_ticker     = EXCLUDED.yahoo_ticker,
                isin             = EXCLUDED.isin,
                matched_name     = EXCLUDED.matched_name,
                similarity_score = EXCLUDED.similarity_score,
                updated_at       = EXCLUDED.updated_at
            """,
            rows,
        )
        conn.commit()
