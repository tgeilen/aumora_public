from fastapi.testclient import TestClient

from app.analysis import ANALYSIS_PROMPT
from app.main import app, get_provider

from .test_chat import FakeProvider


def test_analyze_sends_facts_and_returns_text():
    provider = FakeProvider()
    app.dependency_overrides[get_provider] = lambda: provider
    try:
        facts = {"instruments": [{"ticker": "MSFT", "current": {"trailing_pe": 27.2}}]}
        resp = TestClient(app).post("/analyze", json={"facts": facts})
    finally:
        app.dependency_overrides.clear()

    assert resp.status_code == 200
    body = resp.json()
    assert body["text"] == "Your largest exposure is Apple."
    assert body["model"] == "fake-model"
    req = provider.last_request
    assert req.system[0].text == ANALYSIS_PROMPT  # stable, cacheable prefix
    assert req.tools == []
    assert '"trailing_pe": 27.2' in req.messages[0].content
