from fastapi.testclient import TestClient

from app.main import app, get_enrichment_source

from .conftest import StubSource

app.dependency_overrides[get_enrichment_source] = lambda: StubSource()
client = TestClient(app)


def test_health():
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_valuation_endpoint_returns_blended_metrics():
    payload = {
        "securities": [
            {"identifier": "AAPL", "security_type": "equity", "weight": 0.30},
            {"identifier": "MSFT", "security_type": "equity", "weight": 0.20},
            {"identifier": "1378", "security_type": "equity", "weight": 0.10},
            {"identifier": "FNBO5032", "security_type": "bond", "weight": 0.40},
        ]
    }
    response = client.post("/metrics/valuation", json=payload)
    assert response.status_code == 200

    body = response.json()
    assert body["source"] == "stub"
    assert body["metrics"]["blended_pe"]["value"] == 31.8182
    assert body["universe"]["resolved"] == 2
