"""Offline tests — providers are stubbed, so no key or network is used.

Two layers:
  - conversation/endpoint against a FakeProvider — asserts the neutral request we
    build (cached system prompt + snapshot, history then question) and that the
    neutral response is mapped back onto ChatResponse.
  - the AnthropicProvider adapter in isolation — asserts the neutral->SDK->neutral
    translation (cache_control on system blocks, response text + usage mapping).
"""

import json
from types import SimpleNamespace

import httpx
from fastapi.testclient import TestClient

from app.conversation import answer_question, stream_events
from app.llm import (
    LLMProvider,
    LLMRequest,
    LLMResponse,
    Message,
    SystemBlock,
    ToolCall,
    ToolResult,
    Usage,
    build_provider,
)
from app.llm.anthropic_provider import AnthropicProvider
from app.llm.deepseek_provider import DeepSeekProvider
from app.main import app, get_provider
from app.schemas import ChatRequest
from app.tools import TOOL_SPECS, ToolContext, ToolOutcome, execute_tool


class FakeProvider(LLMProvider):
    """Records the last LLMRequest and returns a canned LLMResponse."""

    def __init__(self):
        self.last_request: LLMRequest | None = None

    @property
    def model(self) -> str:
        return "fake-model"

    def generate(self, request: LLMRequest) -> LLMResponse:
        self.last_request = request
        return LLMResponse(
            text="Your largest exposure is Apple.",
            model=self.model,
            usage=Usage(input_tokens=120, output_tokens=18, cache_read_input_tokens=90),
        )


def _request() -> ChatRequest:
    return ChatRequest(
        question="What is my biggest position?",
        snapshot={
            "totals": {"total_value": 1000.0},
            "top_holdings": [{"name": "Apple", "weight": 0.1}],
        },
        history=[{"role": "user", "content": "hi"}, {"role": "assistant", "content": "hello"}],
    )


def test_answer_question_builds_neutral_request_and_returns_answer():
    provider = FakeProvider()
    resp = answer_question(_request(), provider)

    assert resp.answer == "Your largest exposure is Apple."
    assert resp.model == "fake-model"
    assert resp.usage.cache_read_input_tokens == 90

    req = provider.last_request
    # Two cached system blocks: frozen prompt, then the snapshot.
    assert len(req.system) == 2
    assert all(b.cache for b in req.system)
    assert "ground truth" in req.system[1].text
    assert "Apple" in req.system[1].text
    # History is preserved and the new question is appended last as a user turn.
    assert [m.role for m in req.messages] == ["user", "assistant", "user"]
    assert (req.messages[-1].role, req.messages[-1].content) == (
        "user",
        "What is my biggest position?",
    )


def test_household_memory_injected_as_context_block():
    provider = FakeProvider()
    req = ChatRequest(
        question="q", snapshot={"x": 1},
        household={"goal": "retire by 2045", "risk_tolerance": "moderate"},
    )
    answer_question(req, provider)

    blocks = provider.last_request.system
    assert len(blocks) == 3  # prompt, snapshot, household
    assert all(b.cache for b in blocks)
    assert "HOUSEHOLD MEMORY" in blocks[2].text
    assert "retire by 2045" in blocks[2].text


def test_no_household_block_when_absent():
    provider = FakeProvider()
    answer_question(ChatRequest(question="q", snapshot={"x": 1}), provider)
    assert len(provider.last_request.system) == 2


def test_snapshot_serialization_is_deterministic():
    # Same snapshot, keys in different insertion order -> identical cached block,
    # so the prompt cache prefix stays byte-stable across turns.
    a, b = FakeProvider(), FakeProvider()
    answer_question(ChatRequest(question="q", snapshot={"a": 1, "b": 2}), a)
    answer_question(ChatRequest(question="q", snapshot={"b": 2, "a": 1}), b)
    assert a.last_request.system[1].text == b.last_request.system[1].text


class _FakeMessages:
    def __init__(self, recorder):
        self._recorder = recorder

    def create(self, **kwargs):
        self._recorder.update(kwargs)
        return SimpleNamespace(
            model=kwargs["model"],
            content=[SimpleNamespace(type="text", text="Your largest exposure is Apple.")],
            usage=SimpleNamespace(
                input_tokens=120,
                output_tokens=18,
                cache_read_input_tokens=90,
                cache_creation_input_tokens=0,
            ),
        )


class _FakeAnthropic:
    """Stands in for anthropic.Anthropic — records the last create() call."""

    def __init__(self):
        self.last_call: dict = {}
        self.messages = _FakeMessages(self.last_call)


def test_anthropic_adapter_translates_request_and_response():
    client = _FakeAnthropic()
    provider = AnthropicProvider(model="claude-haiku-4-5", client=client)
    resp = answer_question(_request(), provider)

    assert resp.answer == "Your largest exposure is Apple."
    assert resp.model == "claude-haiku-4-5"
    assert resp.usage.cache_read_input_tokens == 90
    assert provider.model == "claude-haiku-4-5"

    call = client.last_call
    assert call["model"] == "claude-haiku-4-5"
    # Neutral SystemBlock(cache=True) -> SDK text block with ephemeral cache_control.
    assert len(call["system"]) == 2
    assert all(b["cache_control"] == {"type": "ephemeral"} for b in call["system"])
    assert "Apple" in call["system"][1]["text"]
    # No tools this slice -> the SDK call omits the tools key entirely.
    assert "tools" not in call
    assert [m["role"] for m in call["messages"]] == ["user", "assistant", "user"]
    assert call["messages"][-1] == {"role": "user", "content": "What is my biggest position?"}


class _FakeCompletions:
    def __init__(self, recorder):
        self._recorder = recorder

    def create(self, **kwargs):
        self._recorder.update(kwargs)
        message = SimpleNamespace(content="Your largest exposure is Apple.", tool_calls=None)
        return SimpleNamespace(
            model=kwargs["model"],
            choices=[SimpleNamespace(message=message)],
            usage=SimpleNamespace(
                prompt_tokens=120,
                completion_tokens=18,
                prompt_cache_hit_tokens=90,
                prompt_cache_miss_tokens=30,
            ),
        )


class _FakeOpenAI:
    """Stands in for openai.OpenAI — records the last create() call."""

    def __init__(self):
        self.last_call: dict = {}
        self.chat = SimpleNamespace(completions=_FakeCompletions(self.last_call))


def test_deepseek_adapter_translates_request_and_response():
    client = _FakeOpenAI()
    provider = DeepSeekProvider(model="deepseek-chat", client=client)
    resp = answer_question(_request(), provider)

    assert resp.answer == "Your largest exposure is Apple."
    assert resp.model == "deepseek-chat"
    # DeepSeek's automatic cache hits map onto our cache_read field.
    assert resp.usage.cache_read_input_tokens == 90
    assert provider.model == "deepseek-chat"

    call = client.last_call
    assert call["model"] == "deepseek-chat"
    msgs = call["messages"]
    # System blocks fold into one leading system message (no separate `system` arg).
    assert msgs[0]["role"] == "system"
    assert "ground truth" in msgs[0]["content"]
    assert "Apple" in msgs[0]["content"]
    # History then the new question follow the system message.
    assert [m["role"] for m in msgs[1:]] == ["user", "assistant", "user"]
    assert msgs[-1] == {"role": "user", "content": "What is my biggest position?"}
    assert "tools" not in call


def test_factory_routes_provider_by_config(monkeypatch):
    monkeypatch.setenv("DEEPSEEK_API_KEY", "sk-test")
    assert isinstance(build_provider("deepseek", model="deepseek-chat"), DeepSeekProvider)
    assert isinstance(build_provider("anthropic", model="claude-haiku-4-5"), AnthropicProvider)


class ToolCallingProvider(LLMProvider):
    """Calls one tool on the first turn (when tools are offered), then answers."""

    def __init__(self):
        self.calls = 0
        self.last_request: LLMRequest | None = None

    @property
    def model(self) -> str:
        return "tooly"

    def generate(self, request: LLMRequest) -> LLMResponse:
        self.last_request = request
        self.calls += 1
        already_ran_tool = any(m.role == "tool" for m in request.messages)
        if request.tools and not already_ran_tool:
            return LLMResponse(
                tool_calls=[ToolCall(id="t1", name="get_risk_metrics", input={})],
                model=self.model,
                usage=Usage(input_tokens=10, output_tokens=2),
            )
        return LLMResponse(
            text="Your 1Y volatility is 14%.",
            model=self.model,
            usage=Usage(input_tokens=20, output_tokens=5, cache_read_input_tokens=8),
        )


def test_no_tools_offered_without_context():
    provider = FakeProvider()
    answer_question(_request(), provider)  # tool_ctx defaults to None
    assert provider.last_request.tools == []


def test_answer_question_runs_tool_loop(monkeypatch):
    seen = {}

    def fake_execute(name, tool_input, ctx):
        seen["name"], seen["ctx"] = name, ctx
        return ToolOutcome(json.dumps({"vol_1y": 0.14}), artifact={"vol_1y": 0.14}, kind="risk")

    monkeypatch.setattr("app.conversation.execute_tool", fake_execute)

    provider = ToolCallingProvider()
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x")
    resp = answer_question(_request(), provider, ctx)

    assert resp.answer == "Your 1Y volatility is 14%."
    assert provider.calls == 2  # tool round, then the answer round
    assert seen["name"] == "get_risk_metrics"
    assert seen["ctx"].portfolio_id == 7
    # Usage accumulates across both rounds.
    assert resp.usage.input_tokens == 30
    assert resp.usage.cache_read_input_tokens == 8
    # The second request carried the assistant tool-call turn and the tool result.
    msgs = provider.last_request.messages
    assert any(m.role == "assistant" and m.tool_calls for m in msgs)
    tool_turn = next(m for m in msgs if m.role == "tool")
    assert tool_turn.tool_results[0].tool_call_id == "t1"

    # Events transcript: a tool_call, then its artifact, then the answer text.
    types = [e["type"] for e in resp.events]
    assert types == ["tool_call", "artifact", "text"]
    assert resp.events[0]["name"] == "get_risk_metrics"
    assert resp.events[1]["kind"] == "risk" and resp.events[1]["data"] == {"vol_1y": 0.14}
    assert resp.events[2]["content"] == "Your 1Y volatility is 14%."


def test_anthropic_adapter_maps_tool_messages():
    client = _FakeAnthropic()
    provider = AnthropicProvider(model="m", client=client)
    request = LLMRequest(
        system=[SystemBlock("s", cache=True)],
        messages=[
            Message("user", "How risky am I?"),
            Message("assistant", "checking", tool_calls=[ToolCall("t1", "get_risk_metrics", {})]),
            Message("tool", tool_results=[ToolResult("t1", '{"vol":0.14}')]),
        ],
        tools=TOOL_SPECS,
    )
    provider.generate(request)
    msgs = client.last_call["messages"]

    assistant = msgs[1]
    assert assistant["role"] == "assistant"
    assert {"type": "tool_use", "id": "t1", "name": "get_risk_metrics", "input": {}} in assistant[
        "content"
    ]
    # Tool results map to a user turn of tool_result blocks (no "tool" role).
    tool_turn = msgs[2]
    assert tool_turn["role"] == "user"
    assert tool_turn["content"][0]["type"] == "tool_result"
    assert tool_turn["content"][0]["tool_use_id"] == "t1"
    assert "tools" in client.last_call


def test_deepseek_adapter_maps_tool_messages():
    client = _FakeOpenAI()
    provider = DeepSeekProvider(model="deepseek-chat", client=client)
    request = LLMRequest(
        system=[SystemBlock("s")],
        messages=[
            Message("assistant", "checking", tool_calls=[ToolCall("t1", "get_risk_metrics", {})]),
            Message("tool", tool_results=[ToolResult("t1", '{"vol":0.14}')]),
        ],
    )
    provider.generate(request)
    msgs = client.last_call["messages"]

    assistant = next(m for m in msgs if m["role"] == "assistant")
    assert assistant["tool_calls"][0]["id"] == "t1"
    assert assistant["tool_calls"][0]["function"]["name"] == "get_risk_metrics"
    tool_turn = next(m for m in msgs if m["role"] == "tool")
    assert tool_turn["tool_call_id"] == "t1"


class _FakeHttpResponse:
    def __init__(self, status_code, payload):
        self.status_code = status_code
        self._payload = payload

    def json(self):
        return self._payload

    def raise_for_status(self):
        if self.status_code >= 400:
            raise httpx.HTTPError(f"status {self.status_code}")


class _FakeHttpClient:
    def __init__(self, payload, status=200):
        self.payload = payload
        self.status = status
        self.calls = []
        self.posts = []

    def get(self, url, headers=None, params=None):
        self.calls.append((url, headers, params))
        return _FakeHttpResponse(self.status, self.payload)

    def post(self, url, headers=None, json=None):
        self.posts.append((url, headers, json))
        return _FakeHttpResponse(self.status, self.payload)


def test_execute_tool_fetches_valuation_from_core():
    client = _FakeHttpClient({"blended": {"pe": 21.4}})
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x", client=client
    )
    out = json.loads(execute_tool("get_blended_valuation", {}, ctx).content)

    assert out == {"blended": {"pe": 21.4}}
    url, headers, _ = client.calls[0]
    assert url == "http://web:3000/api/v1/portfolios/7/valuation"
    assert headers == {"Accept": "application/json", "Authorization": "Bearer x"}


def test_get_performance_passes_ref_and_charts_series():
    series = [{"date": "2024-01-01", "price": 100.0}, {"date": "2024-06-01", "price": 125.0}]
    client = _FakeHttpClient(
        {"status": "resolved", "name": "Apple", "ticker": "AAPL", "type": "asset",
         "return_pct": 0.25, "series": series}
    )
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x", client=client
    )
    outcome = execute_tool("get_performance", {"ref": "Apple"}, ctx)

    url, _, params = client.calls[0]
    assert url == "http://web:3000/api/v1/portfolios/7/instrument_performance"
    assert params == {"ref": "Apple"}
    # The model summary omits the series; the artifact carries it for the chart.
    assert "series" not in json.loads(outcome.content)
    assert outcome.kind == "performance"
    assert outcome.artifact["series"] == series


def test_get_performance_unknown_returns_no_chart():
    client = _FakeHttpClient({"status": "unknown", "ref": "Zzz"})
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x", client=client
    )
    outcome = execute_tool("get_performance", {"ref": "Zzz"}, ctx)
    assert outcome.kind is None
    assert json.loads(outcome.content)["status"] == "unknown"


def test_project_wealth_passes_params_and_splits_artifact():
    payload = {
        "currency": "EUR",
        "horizon_years": 19.0,
        "starting_value": 65000.0,
        "monthly_contribution": 1000.0,
        "goal": 1000000.0,
        "probability_of_goal": 0.16,
        "terminal": {"p10": 339273.0, "p50": 611405.0, "p90": 1162890.0, "mean": 700000.0},
        "percentiles": {"p10": [65000.0, 70000.0], "p50": [65000.0, 80000.0]},
        "years": [0.0, 1.0],
        "assumption": {"expected_return": 0.07, "volatility_source": "portfolio (returns-based)"},
    }
    client = _FakeHttpClient(payload)
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x", client=client
    )
    outcome = execute_tool(
        "project_wealth",
        {"target_year": 2045, "monthly_contribution": 1000, "goal": 1000000},
        ctx,
    )

    url, _, params = client.posts[0]
    assert url == "http://web:3000/api/v1/portfolios/7/projection"
    # Currency is passed so Core converts the value into the user's display currency.
    assert params == {
        "currency": "USD", "target_year": 2045, "monthly_contribution": 1000, "goal": 1000000,
    }
    # The model summary carries the headline numbers but not the full percentile fan.
    summary = json.loads(outcome.content)
    assert summary["probability_of_goal"] == 0.16
    assert summary["terminal"]["p50"] == 611405.0
    assert "percentiles" not in summary
    # The chart artifact carries the whole payload.
    assert outcome.kind == "wealth_projection"
    assert outcome.artifact["percentiles"] == payload["percentiles"]


def test_remember_about_household_posts_facts():
    client = _FakeHttpClient({"status": "ok", "memory": {"goal": "retire by 2045"}})
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x", client=client
    )
    facts = {"goal": "retire by 2045", "risk_tolerance": "moderate"}
    outcome = execute_tool("remember_about_household", {"facts": facts}, ctx)

    url, headers, body = client.posts[0]
    assert url == "http://web:3000/api/v1/portfolios/7/household_memory"
    assert body == {"facts": facts}
    assert outcome.kind is None  # no chart
    assert json.loads(outcome.content)["status"] == "ok"


def test_get_etf_holdings_summarizes_and_charts():
    holdings = [{"identifier": "AAPL", "name": "Apple", "weight": 0.06},
                {"identifier": "MSFT", "name": "Microsoft", "weight": 0.05}]
    client = _FakeHttpClient(
        {"status": "resolved", "name": "Test ETF", "ticker": "TEST",
         "total_holdings": 2, "holdings": holdings}
    )
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x", client=client
    )
    outcome = execute_tool("get_etf_holdings", {"ref": "TEST"}, ctx)

    url, _, params = client.calls[0]
    assert url == "http://web:3000/api/v1/portfolios/7/etf_top_holdings"
    assert params == {"ref": "TEST"}
    assert outcome.kind == "etf_holdings"
    assert outcome.artifact["holdings"] == holdings
    assert json.loads(outcome.content)["top"][0]["name"] == "Apple"


def test_execute_tool_list_holdings_filters_by_query():
    snapshot = {
        "look_through": {
            "securities": [
                {"identifier": "AAPL", "name": "Apple", "value": 100, "weight": 0.1},
                {"identifier": "MSFT", "name": "Microsoft", "value": 90, "weight": 0.09},
            ]
        }
    }
    client = _FakeHttpClient(snapshot)
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    out = json.loads(execute_tool("list_holdings", {"query": "micro"}, ctx).content)

    assert out["returned"] == 1
    assert out["holdings"][0]["identifier"] == "MSFT"


def test_execute_tool_simulate_position_changes_posts_scenario():
    client = _FakeHttpClient({"diff": {"totals": {"delta": 500.0}}, "resolution": []})
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x",
        currency="EUR", client=client,
    )
    changes = [{"action": "buy", "kind": "etf", "ref": "VWCE", "shares": 5}]
    outcome = execute_tool("simulate_position_changes", {"changes": changes}, ctx)
    out = json.loads(outcome.content)

    assert out["diff"]["totals"]["delta"] == 500.0
    url, headers, body = client.posts[0]
    assert url == "http://web:3000/api/v1/portfolios/7/scenario"
    assert headers == {"Accept": "application/json", "Authorization": "Bearer x"}
    # The display currency is forwarded so the scenario comes back in it.
    assert body == {"mutations": changes, "currency": "EUR"}
    # The scenario carries a chart artifact (the diff) for the frontend.
    assert outcome.kind == "scenario_diff"
    assert outcome.artifact["diff"]["totals"]["delta"] == 500.0


def test_execute_tool_simulate_market_shock_posts_shock():
    client = _FakeHttpClient(
        {"currency": "EUR", "diff": {"totals": {"delta": -250.0}}, "resolution": []}
    )
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x",
        currency="EUR", client=client,
    )
    shocks = [{"target": "sector", "ref": "Technology", "pct": -15}]
    outcome = execute_tool("simulate_market_shock", {"shocks": shocks}, ctx)
    out = json.loads(outcome.content)

    assert out["diff"]["totals"]["delta"] == -250.0
    url, headers, body = client.posts[0]
    assert url == "http://web:3000/api/v1/portfolios/7/shock"
    assert body == {"shocks": shocks, "currency": "EUR"}
    # Reuses the scenario chart.
    assert outcome.kind == "scenario_diff"


def test_simulate_market_shock_forwards_changes_for_adjusted_book():
    client = _FakeHttpClient(
        {"currency": "EUR", "diff": {"totals": {"delta": -100.0}}, "resolution": []}
    )
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer x",
        currency="EUR", client=client,
    )
    shocks = [{"target": "sector", "ref": "Technology", "pct": -20}]
    changes = [{"action": "sell", "kind": "asset", "ref": "AAPL", "all": True}]
    execute_tool("simulate_market_shock", {"shocks": shocks, "changes": changes}, ctx)

    _, _, body = client.posts[0]
    # changes are applied before the shock, so the shock hits the adjusted book.
    assert body == {"shocks": shocks, "currency": "EUR", "changes": changes}


def test_execute_tool_simulate_rejects_empty_changes():
    client = _FakeHttpClient({})
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    out = json.loads(execute_tool("simulate_position_changes", {"changes": []}, ctx).content)
    assert "error" in out
    assert client.posts == []  # never hit Core


def test_simulate_result_drops_full_base_and_scenario_views():
    big_securities = [{"identifier": f"S{i}", "weight": 0.001} for i in range(1500)]
    client = _FakeHttpClient({
        "currency": "EUR",
        "base": {"securities": big_securities},
        "scenario": {"securities": big_securities},
        "diff": {"totals": {"delta": 100.0}},
        "resolution": [],
    })
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    changes = [{"action": "buy"}]
    out = json.loads(execute_tool("simulate_position_changes", {"changes": changes}, ctx).content)

    assert set(out.keys()) == {"currency", "diff", "resolution"}
    assert "base" not in out and "scenario" not in out
    assert out["diff"]["totals"]["delta"] == 100.0


def test_get_risk_metrics_drops_chart_payload():
    client = _FakeHttpClient({
        "windows": {"1Y": {"volatility": 0.16}},
        "charts": {"cloud": [[0, 0]] * 2000},
    })
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("get_risk_metrics", {}, ctx)
    out = json.loads(outcome.content)
    assert "charts" not in out
    assert out["windows"]["1Y"]["volatility"] == 0.16
    assert outcome.kind == "risk"  # signals the frontend to embed RiskSection


def test_get_risk_metrics_keeps_top_attribution_contributors():
    positions = [{"identifier": f"X{i}", "percent_of_risk": 1.0 - i * 0.01} for i in range(25)]
    client = _FakeHttpClient({
        "windows": {"1Y": {"volatility": 0.16}},
        "attribution": {"portfolio_volatility": 0.17, "positions": positions},
        "charts": {"cloud": [[0, 0]] * 2000},
    })
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    out = json.loads(execute_tool("get_risk_metrics", {}, ctx).content)
    # Attribution summary stays; the long tail of small contributors is trimmed.
    assert out["attribution"]["portfolio_volatility"] == 0.17
    assert len(out["attribution"]["positions"]) == 10
    assert out["attribution"]["positions"][0]["identifier"] == "X0"


def test_get_valuation_drops_per_sector_holdings():
    client = _FakeHttpClient({
        "metrics": {"blended_pe": {"value": 38.1}},
        "sector_breakdown": [{"sector": "Technology", "pe": 38.8, "securities": [{"x": 1}]}],
        "universe": {"resolved": 100, "unresolved_sample": ["A", "B"]},
    })
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("get_blended_valuation", {}, ctx)
    out = json.loads(outcome.content)
    assert outcome.kind == "valuation"
    assert "securities" not in out["sector_breakdown"][0]
    assert "unresolved_sample" not in out["universe"]
    assert out["metrics"]["blended_pe"]["value"] == 38.1


def test_execute_tool_translates_503_to_error():
    client = _FakeHttpClient({}, status=503)
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    out = json.loads(execute_tool("get_risk_metrics", {}, ctx).content)
    assert "error" in out


def test_execute_tool_translates_401_to_auth_error():
    # A rejected credential must read as an auth failure, not "engine unreachable".
    client = _FakeHttpClient({}, status=401)
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, auth_header="Bearer stale", client=client
    )
    out = json.loads(execute_tool("get_risk_metrics", {}, ctx).content)
    assert "not authorized" in out["error"]


def test_stream_events_emits_ordered_transcript(monkeypatch):
    def fake(name, ti, ctx):
        return ToolOutcome(json.dumps({"vol_1y": 0.14}), artifact={"vol_1y": 0.14}, kind="risk")

    monkeypatch.setattr("app.conversation.execute_tool", fake)
    provider = ToolCallingProvider()
    ctx = ToolContext(core_base_url="http://web", portfolio_id=7, auth_header="Bearer x")
    events = list(stream_events(_request(), provider, ctx))

    # tool_call is emitted BEFORE execution; tool_result then artifact after.
    assert [e["type"] for e in events] == ["tool_call", "tool_result", "artifact", "text", "done"]
    assert events[0]["name"] == "get_risk_metrics" and events[0]["id"] == "t1"
    assert events[1] == {"type": "tool_result", "id": "t1", "ok": True}
    assert events[2]["kind"] == "risk" and events[2]["id"] == "t1"
    assert events[3]["content"] == "Your 1Y volatility is 14%."
    done = events[-1]
    assert done["answer"] == "Your 1Y volatility is 14%."
    assert done["usage"]["input_tokens"] == 30


def test_chat_stream_endpoint_streams_ndjson():
    app.dependency_overrides[get_provider] = lambda: FakeProvider()
    try:
        client = TestClient(app)
        body = {"question": "hi", "snapshot": {"x": 1}}
        with client.stream("POST", "/chat/stream", json=body) as resp:
            assert resp.status_code == 200
            assert resp.headers["content-type"].startswith("application/x-ndjson")
            events = [json.loads(line) for line in resp.iter_lines() if line]
        # No tools (no portfolio_id/auth) -> just the answer text, then done.
        assert [e["type"] for e in events] == ["text", "done"]
        assert events[0]["content"] == "Your largest exposure is Apple."
        assert events[1]["answer"] == "Your largest exposure is Apple."
    finally:
        app.dependency_overrides.clear()


def test_health_endpoint():
    assert TestClient(app).get("/health").json() == {"status": "ok"}


def test_chat_endpoint_uses_injected_provider():
    app.dependency_overrides[get_provider] = lambda: FakeProvider()
    try:
        client = TestClient(app)
        resp = client.post(
            "/chat",
            json={"question": "What is my biggest position?", "snapshot": {"x": 1}, "history": []},
        )
        assert resp.status_code == 200
        assert resp.json()["answer"] == "Your largest exposure is Apple."
    finally:
        app.dependency_overrides.clear()


def test_get_performance_period_sets_from_and_summarizes_risk():
    client = _FakeHttpClient(
        {"status": "resolved", "name": "Apple", "ticker": "AAPL", "type": "asset",
         "return_pct": 1.5, "annualized_return": 0.2, "annualized_volatility": 0.28,
         "max_drawdown": -0.31, "series": [{"date": "2021-01-04", "price": 100.0}]}
    )
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("get_performance", {"ref": "Apple", "period": "5y"}, ctx)

    _, _, params = client.calls[0]
    assert params["ref"] == "Apple"
    from datetime import date
    assert (date.today() - date.fromisoformat(params["from"])).days == 1826
    summary = json.loads(outcome.content)
    assert summary["annualized_return"] == 0.2 and summary["max_drawdown"] == -0.31
    assert "series" not in summary


def test_get_performance_period_helpers():
    from datetime import date

    from app.tools import _period_start

    today = date(2026, 11, 29)
    assert _period_start("ytd", today) == date(2026, 1, 1)
    assert _period_start("max", today) == date(1980, 1, 1)
    assert _period_start("3m", today) == date(2026, 8, 29)

    client = _FakeHttpClient({})
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    bad = json.loads(execute_tool("get_performance", {"ref": "X", "period": "2w"}, ctx).content)
    assert "unknown period" in bad["error"]
    assert client.calls == []


def test_get_fundamentals_reads_core_and_has_no_chart():
    payload = {"status": "resolved", "name": "Apple", "ticker": "AAPL",
               "fundamentals": {"trailing_pe": 31.2}, "as_of": "2026-11-29T10:00:00+00:00"}
    client = _FakeHttpClient(payload)
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("get_fundamentals", {"ref": "Apple"}, ctx)

    url, _, params = client.calls[0]
    assert url == "http://web:3000/api/v1/portfolios/7/instrument_fundamentals"
    assert params == {"ref": "Apple"}
    assert json.loads(outcome.content)["fundamentals"]["trailing_pe"] == 31.2
    assert outcome.kind is None and outcome.artifact is None


def test_get_fundamentals_requires_ref():
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=_FakeHttpClient({}))
    outcome = execute_tool("get_fundamentals", {}, ctx)
    assert "provide an instrument" in json.loads(outcome.content)["error"]


def test_compare_instruments_sends_refs_and_keeps_chart_out_of_model_context():
    payload = {"status": "resolved", "common_start": "2025-11-28",
               "instruments": [{"ref": "AAPL", "return_common_window": 0.2},
                               {"ref": "MSFT", "return_common_window": 0.1}],
               "chart": {"keys": [], "points": [{"date": "2025-11-28", "AAPL": 0.0}]}}
    client = _FakeHttpClient(payload)
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("compare_instruments", {"refs": ["AAPL", " MSFT "], "period": "3y"}, ctx)

    url, _, params = client.calls[0]
    assert url.endswith("/portfolios/7/instrument_comparison")
    assert params["refs"] == "AAPL,MSFT" and "from" in params
    assert "chart" not in json.loads(outcome.content)
    assert outcome.kind == "comparison" and outcome.artifact["chart"]["points"]


def test_compare_instruments_validates_ref_count():
    client = _FakeHttpClient({})
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    out = json.loads(execute_tool("compare_instruments", {"refs": ["AAPL"]}, ctx).content)
    assert "2-5" in out["error"] and client.calls == []


def test_get_financials_drops_nulls_for_model_but_not_chart():
    payload = {"status": "resolved", "ticker": "AAPL", "source": "sec",
               "periods": [{"period_end": "2026-09-26", "revenue": 1.0, "ebitda": None}],
               "ratios": [{"period_end": "2026-09-26", "net_margin": 0.27, "fcf_margin": None}]}
    client = _FakeHttpClient(payload)
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("get_financials",
                           {"ref": "Apple", "frequency": "quarterly", "periods": 6}, ctx)

    _, _, params = client.calls[0]
    assert params == {"ref": "Apple", "frequency": "quarterly", "periods": 6}
    model = json.loads(outcome.content)
    assert "ebitda" not in model["periods"][0] and "fcf_margin" not in model["ratios"][0]
    assert outcome.kind == "financials" and outcome.artifact["periods"][0]["ebitda"] is None


def test_get_financials_unknown_has_no_chart():
    client = _FakeHttpClient({"status": "unknown", "ref": "Zzz"})
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("get_financials", {"ref": "Zzz"}, ctx)
    assert outcome.kind is None


def test_stream_emits_heartbeats_while_the_model_is_slow(monkeypatch):
    import time

    from app import conversation
    from app.llm import LLMResponse, Usage
    from app.schemas import ChatRequest

    class SlowProvider:
        model = "slow"

        def generate(self, request):
            time.sleep(0.25)
            return LLMResponse(text="done", tool_calls=[], model="slow", usage=Usage())

    monkeypatch.setattr(conversation, "HEARTBEAT_SECONDS", 0.1)
    req = ChatRequest(question="q", snapshot={}, history=[])
    events = list(conversation.stream_events(req, SlowProvider()))
    types = [e["type"] for e in events]
    assert types.count("ping") >= 1
    assert types[-2:] == ["text", "done"]
    # The non-streaming answer never carries pings.
    assert conversation.answer_question(req, SlowProvider()).answer == "done"


def test_invalid_tool_arguments_become_a_tool_error():
    import json

    from app.llm.deepseek_provider import _arguments
    from app.tools import execute_tool

    args = _arguments('{"refs": ["NVDA", "MS')
    assert "_invalid_arguments" in args
    outcome = execute_tool("compare_instruments", args, None)
    assert "not valid JSON" in json.loads(outcome.content)["error"]


def test_propose_portfolio_changes_returns_confirmation_card():
    proposal = {
        "id": 3, "status": "pending",
        "operations": [{"op": "update", "name": "Apple", "ticker": "AAPL",
                        "shares_before": 5.0, "shares_after": 10.0, "value_after": 2000.0}],
    }
    client = _FakeHttpClient({"status": "proposed", "proposal": proposal})
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, currency="EUR", client=client
    )
    changes = [{"action": "buy", "ref": "AAPL", "shares": 5}]
    outcome = execute_tool("propose_portfolio_changes", {"changes": changes}, ctx)
    out = json.loads(outcome.content)

    url, _, body = client.posts[0]
    assert url == "http://web:3000/api/v1/portfolios/7/change_proposals"
    assert body == {"changes": changes, "currency": "EUR"}
    assert out["status"] == "awaiting_confirmation"
    assert out["operations"][0]["shares_after"] == 10.0
    assert outcome.kind == "portfolio_changes"
    assert outcome.artifact["id"] == 3


def test_propose_portfolio_changes_without_card_when_unclear():
    issues = [{"ref": "Apple", "status": "ambiguous", "candidates": []}]
    client = _FakeHttpClient({"status": "needs_clarification", "issues": issues})
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool(
        "propose_portfolio_changes", {"changes": [{"action": "sell", "ref": "Apple"}]}, ctx
    )

    assert json.loads(outcome.content)["issues"] == issues
    assert outcome.kind is None and outcome.artifact is None


def test_done_event_carries_tool_context(monkeypatch):
    monkeypatch.setattr(
        "app.conversation.execute_tool",
        lambda name, ti, ctx: ToolOutcome(json.dumps({"vol_1y": 0.14})),
    )
    ctx = ToolContext(core_base_url="http://web", portfolio_id=7, auth_header="Bearer x")
    done = list(stream_events(_request(), ToolCallingProvider(), ctx))[-1]

    assert done["context"].startswith("get_risk_metrics(")
    assert '"vol_1y": 0.14' in done["context"]


def test_history_context_is_sent_back_to_the_model():
    provider = FakeProvider()
    req = _request()
    req.history[1].context = 'get_risk_metrics({}) -> {"vol_1y": 0.14}'
    answer_question(req, provider)

    # The turn itself stays clean; the data rides in a reference system block.
    assert provider.last_request.messages[1].content == "hello"
    block = provider.last_request.system[-1].text
    assert block.startswith("EARLIER TOOL RESULTS") and "vol_1y" in block and '"hi"' in block


def test_echoed_tool_data_is_stripped_from_answers():
    from app.conversation import _clean

    assert _clean("Answer.\n\n<tool_data>\nget_risk({}) -> {...}\n</tool_data>") == "Answer."
    assert _clean("Answer.\n<tool_data>\nget_risk({}) -> {cut off") == "Answer."


def test_long_history_is_summarized_and_cached(monkeypatch):
    monkeypatch.setattr("app.conversation.HISTORY_MAX_CHARS", 100)
    monkeypatch.setattr("app.conversation._SUMMARY_CACHE", __import__("collections").OrderedDict())
    calls = []

    class Summarizing(FakeProvider):
        def generate(self, request):
            if request.system[0].text.startswith("Summarize"):
                calls.append(request)
                text = "- owner asked about Apple"
                return LLMResponse(text=text, model=self.model, usage=Usage())
            return super().generate(request)

    history = []
    for i in range(7):  # 14 messages of 40 chars each
        history += [{"role": "user", "content": f"question {i} " + "x" * 30},
                    {"role": "assistant", "content": f"answer {i} " + "y" * 32}]
    provider = Summarizing()
    req = ChatRequest(question="and now?", snapshot={}, history=history)
    answer_question(req, provider)

    msgs = provider.last_request.messages
    # cut = 14 - 6 = 8 (a multiple of 6 -> 6): summary pair + last 8 messages + question
    assert msgs[0].content.startswith("[Summary of our earlier conversation]")
    assert "owner asked about Apple" in msgs[0].content
    assert msgs[2].content.startswith("question 3")
    assert len(msgs) == 2 + 8 + 1

    answer_question(ChatRequest(question="again", snapshot={}, history=history), provider)
    assert len(calls) == 1  # same older part -> cached summary


def test_project_wealth_forwards_hypotheticals():
    client = _FakeHttpClient({"terminal": {"p50": 1.0}, "assumption": {}})
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    mix = [{"ref": "EUNL", "weight": 0.8}, {"ref": "EXXT", "weight": 0.2}]
    execute_tool(
        "project_wealth",
        {"years": 20, "start_value": 0, "monthly_contribution": 500, "mix": mix,
         "use_historical_return": True, "changes": []},
        ctx,
    )
    _, _, body = client.posts[0]
    assert body == {"currency": "USD", "years": 20, "start_value": 0, "monthly_contribution": 500,
                    "mix": mix, "expected_return": "historical"}


def test_project_wealth_unresolved_mix_asks_instead_of_charting():
    client = _FakeHttpClient({"status": "needs_clarification", "unresolved": [{"ref": "World"}]})
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("project_wealth", {"mix": [{"ref": "World", "weight": 1}]}, ctx)
    assert outcome.kind is None
    assert json.loads(outcome.content)["status"] == "needs_clarification"


def test_return_breakdown_requests_period_and_charts():
    client = _FakeHttpClient({"return_pct": 4.2, "positions": [{"name": "A", "total_pp": 3.1}]})
    ctx = ToolContext(
        core_base_url="http://web:3000", portfolio_id=7, currency="EUR", client=client
    )
    outcome = execute_tool("get_return_breakdown", {"period": "ytd"}, ctx)
    url, _, params = client.calls[0]
    assert url.endswith("/portfolios/7/contribution")
    assert params["currency"] == "EUR" and params["from"].endswith("-01-01")
    assert outcome.kind == "return_breakdown"
    assert json.loads(outcome.content)["positions"][0]["total_pp"] == 3.1


def test_correlations_for_refs_and_holdings():
    ok = {"status": "ok", "labels": ["A", "B"], "matrix": [[1, 0.97], [0.97, 1]],
          "pairs": [{"a": "A", "b": "B", "correlation": 0.97}], "near_duplicates": []}
    client = _FakeHttpClient(ok)
    ctx = ToolContext(core_base_url="http://web:3000", portfolio_id=7, client=client)
    outcome = execute_tool("get_correlations", {"refs": ["EUNL", "IWDA"]}, ctx)
    assert client.calls[0][2] == {"refs": "EUNL,IWDA"}
    assert outcome.kind == "correlation" and "matrix" not in json.loads(outcome.content)

    execute_tool("get_correlations", {}, ctx)
    assert client.calls[1][2] is None
