"""Re-resolve stored identifier mappings that point at a cross-listing.

Older name resolution preferred e.g. London/Vienna/Mexico lines (AAPL -> 0R2V.L,
NVDA -> NVDA.MX) because US exchanges weren't known and provider country names
are German. This re-runs the (fixed) resolver for those rows only and updates a
mapping when the new pick is a home listing.

    python -m app.scripts.fix_cross_listings            # dry run, prints the diff
    python -m app.scripts.fix_cross_listings --apply    # write changes
"""

from __future__ import annotations

import argparse
import time

from ..db import _connect
from ..db import identifier_mappings_repo as id_repo
from ..enrichment.name_resolver import looks_like_cross_listing, resolve_by_name


def suspicious_rows() -> list[tuple[str, str, str, str]]:
    with _connect() as conn, conn.cursor() as cur:
        cur.execute(
            """
            SELECT m.identifier, m.yahoo_ticker, a.name, a.country
            FROM asset_identifier_mappings m
            JOIN LATERAL (
              SELECT name, country FROM assets
              WHERE identifier = m.identifier AND name IS NOT NULL
              ORDER BY id LIMIT 1
            ) a ON true
            WHERE m.yahoo_ticker IS NOT NULL
            ORDER BY m.identifier
            """
        )
        rows = cur.fetchall()
    return [r for r in rows if looks_like_cross_listing(r[1], r[3])]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--delay", type=float, default=0.4)
    args = parser.parse_args()

    rows = suspicious_rows()
    print(f"{len(rows)} suspicious mappings")
    changes, unchanged = [], 0
    for identifier, old, name, country in rows:
        mapping = resolve_by_name(identifier, name, country)
        time.sleep(args.delay)
        new = mapping and mapping["yahoo_ticker"]
        if new and new != old and not looks_like_cross_listing(new, country):
            changes.append(mapping)
            print(f"  {identifier:8} {old:12} -> {new:12} ({country})")
        else:
            unchanged += 1
    print(f"{len(changes)} fixed, {unchanged} left as is")
    if args.apply and changes:
        id_repo.upsert_many(changes)
        print("applied")


if __name__ == "__main__":
    main()
