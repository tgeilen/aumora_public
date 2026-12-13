"""Unit tests for the Yahoo adapter's value normalization helpers.
These don't import yfinance (it's lazy-loaded) and never hit the network."""

import pytest

from app.enrichment.yahoo import _normalize_yield, _positive


def test_positive_keeps_positive_floats():
    assert _positive(37.7) == 37.7


def test_positive_rejects_zero_negative_and_garbage():
    assert _positive(0) is None
    assert _positive(-5) is None
    assert _positive(None) is None
    assert _positive("n/a") is None


def test_yield_percent_number_is_converted_to_fraction():
    # yfinance returns 0.35 to mean 0.35%, 2.38 to mean 2.38%
    assert _normalize_yield(0.35) == pytest.approx(0.0035)
    assert _normalize_yield(2.38) == pytest.approx(0.0238)


def test_yield_zero_or_missing_is_none():
    assert _normalize_yield(0) is None
    assert _normalize_yield(None) is None
