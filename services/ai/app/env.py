"""Environment helpers that treat a blank value as unset.

Container platforms (Coolify, and docker-compose `- VAR` pass-throughs) often
inject a variable as an *empty string* rather than omitting it. `os.getenv(name,
default)` only returns the default when the variable is absent, so an empty value
slips straight through — and `int("")` raises, an empty `AI_PROVIDER` selects no
adapter, etc. These helpers fall back to the default when the value is missing or
blank, so a stray empty env var can't crash the service at boot.
"""

from __future__ import annotations

import os


def env_str(name: str, default: str) -> str:
    val = os.getenv(name)
    return val.strip() if val and val.strip() else default


def env_int(name: str, default: int) -> int:
    val = os.getenv(name)
    if val and val.strip():
        try:
            return int(val.strip())
        except ValueError:
            return default
    return default
