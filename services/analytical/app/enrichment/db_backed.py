"""Database-backed enrichment adapter (cache-aside pattern).

Checks the persistent fundamentals store first; falls back to live Yahoo for
any tickers not yet attempted (or whose not_found entry has expired). Saves both
successful results and not_found sentinels so dead tickers aren't retried within
the TTL window.
"""

from ..db import fundamentals_repo as repo
from .base import Fundamentals, RateLimitedError
from .yahoo import YahooAdapter


class DatabaseBackedAdapter:
    name = "yahoo_finance"

    def __init__(self, yahoo: YahooAdapter | None = None):
        self._yahoo = yahoo or YahooAdapter()

    def fetch(self, tickers: list[str]) -> dict[str, Fundamentals]:
        try:
            attempted = repo.get_attempted_tickers(tickers)
            found = repo.get_many(tickers)
        except Exception as e:
            print(f"[db_backed] DB unavailable, falling back to live Yahoo: {e}")
            return self._yahoo.fetch(tickers)

        # Only attempt tickers we haven't tried yet (or whose not_found TTL expired)
        missing = [t for t in tickers if t not in attempted]
        if missing:
            try:
                live = self._yahoo.fetch(missing)
            except RateLimitedError:
                print("[db_backed] Yahoo rate-limited — serving DB cache only, skipping live fetch")
                return found  # return whatever was already in the cache

            not_found = [t for t in missing if t not in live]
            try:
                if live:
                    repo.upsert_many(live)
                if not_found:
                    repo.upsert_not_found(not_found)
                    more = "..." if len(not_found) > 5 else ""
                    print(
                        f"[db_backed] cached {len(not_found)} not-found tickers: "
                        f"{not_found[:5]}{more}"
                    )
            except Exception as e:
                print(f"[db_backed] DB write failed (data still returned): {e}")

            found.update(live)

        return found
