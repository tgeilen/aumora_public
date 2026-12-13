"""Refetch cached fundamentals that predate the sector/industry columns, so
peer percentiles have a universe. Throttled; resumable (only rows missing a
sector are picked up).

    python -m app.scripts.backfill_sectors [--limit 2000] [--batch 20]
"""

from __future__ import annotations

import argparse
import time

from ..db import fundamentals_repo as repo
from ..enrichment.base import RateLimitedError
from ..enrichment.yahoo import YahooAdapter


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--limit", type=int, default=2000)
    parser.add_argument("--batch", type=int, default=20)
    parser.add_argument("--pause", type=float, default=3.0)
    args = parser.parse_args()

    adapter = YahooAdapter(max_workers=4, fetch_deadline_seconds=40.0)
    tickers = repo.tickers_missing_sector(args.limit)
    print(f"{len(tickers)} tickers without sector")
    done = labelled = 0
    i = 0
    backoff = 60
    while i < len(tickers):
        chunk = tickers[i : i + args.batch]
        try:
            fetched = adapter.fetch(chunk)
        except RateLimitedError:
            print(f"rate-limited at {i}; sleeping {backoff}s")
            time.sleep(backoff)
            backoff = min(backoff * 2, 900)
            continue
        backoff = 60
        repo.upsert_many(fetched)
        done += len(chunk)
        labelled += sum(1 for f in fetched.values() if f.sector)
        print(f"{done}/{len(tickers)} processed, {labelled} with sector")
        i += args.batch
        time.sleep(args.pause)


if __name__ == "__main__":
    main()
