# Aumora AI Intelligence Service

Python · FastAPI · Anthropic SDK. The intelligence layer from `VISION.md` and
`ROADMAP.md` M3: it **narrates the portfolio, it does not compute it**. Rails
Core assembles a condensed Portfolio Snapshot and posts it here with the user's
question; this service asks Claude (clarity-not-advice system prompt, prompt
caching) and returns the answer. Internal-only on the `coolify` network; reached
by Core as `http://ai:8001`.

## Status
- `POST /chat` — stateless: `{ question, snapshot, history, portfolio_id }` →
  `{ answer, model, usage }`.
- Snapshot-in-context **plus tool use** (see below). **No persistence** (Rails owns
  history).
- `GET /health` for the container healthcheck.
- LLM boundary is **provider-agnostic** (see below).

Next: conversation + household memory (Rails Core DB), streaming, evals.

## Tool use (engine computes, AI narrates)
The condensed snapshot is the standing context (totals, top look-through holdings,
sector/country breakdowns). Anything beyond it is fetched on demand by **tools that
read Rails Core's endpoints** — the AI never computes a figure, it fetches one
(`app/tools.py`):
- `get_blended_valuation` → `GET /valuation`
- `get_risk_metrics` → `GET /risk`
- `list_holdings` → `GET /snapshot` (long tail / specific-company lookup)
- `simulate_position_changes` → `POST /scenario` (what-if: buy/sell/resize/replace
  → exposure/concentration/sector diff; nothing persisted)

`conversation.py` runs the agentic loop against the neutral `LLMProvider` (so it
works for any provider): generate → execute tool calls → feed results back → repeat,
capped at `AI_MAX_TOOL_ROUNDS` (tools are withheld on the final round, forcing a
text answer). Tool failures return `{"error": …}` so the model narrates the gap
honestly instead of crashing the loop.

**Auth & scoping:** Core forwards the caller's `Authorization` bearer token to
`/chat`; the AI service reuses it for every tool callback, so a tool read is scoped
to exactly the portfolios that user may see (Devise-JWT, denylist strategy → the
token is reusable until logout/expiry). Tools run only when both `portfolio_id` and
the token are present; otherwise the model answers from the snapshot alone.

## Model- and provider-agnostic (hard requirement) — built
The LLM boundary is swappable by **config only**: switch model *and* provider
(Anthropic / OpenAI / Google / local / …) via `AI_PROVIDER` + `AI_MODEL` env, with
**no code changes** (VISION.md §6.2, ARCHITECTURE_TARGET.md). The design, in `app/llm/`:
- `base.py` — the neutral `LLMProvider` interface + request/response types
  (`LLMRequest`/`LLMResponse`: system, messages, tools → text + tool_calls + usage).
  Conversation/tool code imports **only** these; **no provider SDK type leaks past
  an adapter**, and `LLMProviderError` normalizes every provider failure.
- `anthropic_provider.py` — `AnthropicProvider`, the only module importing the
  Anthropic SDK. Translates neutral → Messages API and back, normalizing prompt
  caching (`SystemBlock(cache=True)`) and tool-schema shape.
- `deepseek_provider.py` — `DeepSeekProvider`, via the OpenAI SDK against DeepSeek's
  OpenAI-compatible endpoint. Folds system blocks into a leading `system` message,
  maps tools to OpenAI function-calling shape, and reads DeepSeek's automatic
  cache-hit count (`prompt_cache_hit_tokens`) into the neutral usage. Demonstrates
  the swap: a second provider with **zero** caller changes.
- `factory.py` — `build_provider()` picks the adapter from `AI_PROVIDER`
  (`anthropic` | `deepseek`). Adding a provider = one new adapter file + one branch
  here; the imports are lazy so only the selected adapter's SDK must be installed.
  Same source-agnostic pattern as the enrichment adapter.

## Endpoints
- `GET /health` → `{"status": "ok"}`
- `GET /` → service metadata + active model
- `POST /chat` → `ChatResponse` (see `app/schemas.py`)

## Config (env)
- `AI_PROVIDER` — adapter to use, default `anthropic`. Supported: `anthropic`,
  `deepseek`. Switching is an env change (also set `AI_MODEL` to a model that
  provider serves).
- `AI_MODEL` — model id. Default `claude-haiku-4-5` (Anthropic, cheapest tier).
  For DeepSeek use e.g. `deepseek-chat` (or `deepseek-reasoner`).
- `ANTHROPIC_API_KEY` — required when `AI_PROVIDER=anthropic`.
- `DEEPSEEK_API_KEY` — required when `AI_PROVIDER=deepseek`.
  `DEEPSEEK_BASE_URL` optionally overrides the endpoint (default
  `https://api.deepseek.com`).
- `AI_MAX_TOKENS` — answer cap, default `4096`.
- `AI_MAX_TOOL_ROUNDS` — max tool round-trips per question, default `5`.
- `CORE_BASE_URL` — Rails Core base URL for tool callbacks. Default
  `http://localhost:3000` (dev); `http://web` in prod (Thrust fronts Rails on :80).

Provider secrets are Coolify-managed in prod, local env in dev. Only the selected
provider's key is needed.

## Local dev
```sh
cd services/ai
python -m venv .venv && .venv/bin/pip install -r requirements.txt
export ANTHROPIC_API_KEY=sk-ant-...
.venv/bin/uvicorn app.main:app --reload --port 8001
```
`bin/dev` (foreman) also starts it via `Procfile.dev`.

## Tests
```sh
.venv/bin/pip install -r requirements-test.txt
ruff check . && python -m pytest
```
The Anthropic client is dependency-injected and stubbed, so tests run offline
with no API key.
