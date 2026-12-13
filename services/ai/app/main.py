"""Aumora AI Intelligence Service (FastAPI, provider-agnostic LLM boundary).

Stateless narrator over a Portfolio Snapshot. Rails Core posts the condensed
snapshot + question + history; this service runs it through the configured
`LLMProvider` (app/llm) and returns the answer. It owns no portfolio math — the
engine computes, this layer narrates (VISION.md §6.1, ROADMAP.md M3). The model
and provider are chosen by config (`AI_PROVIDER` + `AI_MODEL`), never in code.
"""

import json
import logging
import os
from typing import Annotated

from fastapi import Depends, FastAPI, Header, HTTPException
from fastapi.responses import StreamingResponse

from .analysis import analyze
from .conversation import answer_question, stream_events
from .llm import DEFAULT_MODEL, DEFAULT_PROVIDER, LLMProvider, LLMProviderError, build_provider
from .schemas import AnalyzeRequest, ChatRequest, ChatResponse
from .tools import ToolContext

app = FastAPI(title="Aumora AI Intelligence Service", version="0.1.0")
log = logging.getLogger("uvicorn.error")

# Rails Core on the internal coolify network (service name `web`); localhost in dev.
# Tools read back from here, so the AI never computes — it fetches computed facts.
CORE_BASE_URL = os.getenv("CORE_BASE_URL", "http://localhost:3000")


def get_provider() -> LLMProvider:
    """Build the configured LLM provider (injected so tests override it).

    Misconfiguration (e.g. a missing API key) surfaces as a clean 502 rather than
    a stack trace — and as a neutral LLMProviderError, never a provider SDK type.
    """
    try:
        return build_provider()
    except LLMProviderError as exc:
        raise HTTPException(status_code=502, detail="AI service not configured") from exc


@app.get("/health")
def health() -> dict:
    return {"status": "ok"}


@app.get("/")
def root() -> dict:
    return {
        "service": "aumora-ai",
        "version": "0.1.0",
        "provider": DEFAULT_PROVIDER,
        "model": DEFAULT_MODEL,
        "endpoints": ["/health", "/chat"],
    }


def _tool_context(request: ChatRequest, authorization: str | None) -> ToolContext | None:
    # Tools are enabled only with both a portfolio id and the caller's bearer token
    # (forwarded by Core) — tool calls read Core back scoped to that user. Without
    # them, the model answers from the in-context snapshot alone.
    if request.portfolio_id is None or not authorization:
        return None
    return ToolContext(
        core_base_url=CORE_BASE_URL,
        portfolio_id=request.portfolio_id,
        auth_header=authorization,
        currency=request.currency,
    )


@app.post("/analyze")
def analyze_stocks(
    request: AnalyzeRequest,
    provider: Annotated[LLMProvider, Depends(get_provider)],
) -> dict:
    """Narrate engine-computed stock facts (Compare tab's AI analysis)."""
    try:
        return analyze(request.facts, provider)
    except LLMProviderError as exc:
        raise HTTPException(status_code=502, detail=f"AI provider error: {exc}") from exc


@app.post("/chat", response_model=ChatResponse)
def chat(
    request: ChatRequest,
    provider: Annotated[LLMProvider, Depends(get_provider)],
    authorization: Annotated[str | None, Header()] = None,
) -> ChatResponse:
    try:
        return answer_question(request, provider, _tool_context(request, authorization))
    except LLMProviderError as exc:
        # Auth, rate-limit, overload, upstream 5xx — normalized by the adapter.
        raise HTTPException(status_code=502, detail=f"AI provider error: {exc}") from exc


@app.post("/chat/stream")
def chat_stream(
    request: ChatRequest,
    provider: Annotated[LLMProvider, Depends(get_provider)],
    authorization: Annotated[str | None, Header()] = None,
) -> StreamingResponse:
    """Same loop as /chat, streamed as newline-delimited JSON events so the UI can
    show tool calls running and charts appearing live. The HTTP status is already
    committed once streaming starts, so a mid-stream provider failure is delivered
    as an `error` event rather than a 5xx."""
    tool_ctx = _tool_context(request, authorization)

    def ndjson():
        try:
            for event in stream_events(request, provider, tool_ctx):
                yield json.dumps(event, default=str) + "\n"
        except LLMProviderError as exc:
            log.warning("chat stream: provider error: %s", exc)
            yield json.dumps({"type": "error", "message": f"AI provider error: {exc}"}) + "\n"
        except Exception as exc:  # noqa: BLE001 — never end the stream silently
            log.exception("chat stream failed")
            message = f"The answer failed: {type(exc).__name__}"
            yield json.dumps({"type": "error", "message": message}) + "\n"

    # X-Accel-Buffering disables nginx-style proxy buffering so events flush live.
    return StreamingResponse(
        ndjson(),
        media_type="application/x-ndjson",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )
