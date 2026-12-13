"""Request/response contracts for the AI intelligence service.

The /chat endpoint consumes a *condensed* Portfolio Snapshot assembled by Rails
(PortfolioSnapshot#to_ai_context) plus the user's question and prior turns. It is
stateless: Rails owns conversation persistence and passes the history each call
(ROADMAP.md M3, slice 1 — request/response, no tools, no server-side memory).
"""

from pydantic import BaseModel, Field


class ChatMessage(BaseModel):
    role: str  # "user" | "assistant"
    content: str
    # Assistant turns: compact tool data behind that answer (the `context` of its
    # `done` event), so follow-ups can reuse the figures without re-fetching.
    context: str | None = None


class ChatRequest(BaseModel):
    question: str
    # Condensed snapshot (computed facts + provenance) — the AI's ground truth.
    snapshot: dict = Field(default_factory=dict)
    # Prior turns, oldest first; excludes the current question.
    history: list[ChatMessage] = Field(default_factory=list)
    # The portfolio the tools may read back from Core. When absent (or no auth
    # header), the model runs snapshot-only with no tools.
    portfolio_id: int | None = None
    # The user's display currency — the snapshot is already converted to it by
    # Core; forwarded so scenario tool callbacks return the same currency.
    currency: str = "USD"
    # Durable facts Aumora remembers about the owner (goals, risk tolerance, …),
    # injected as a context block so the advisor isn't amnesiac each session.
    household: dict | None = None


class ChatUsage(BaseModel):
    input_tokens: int = 0
    output_tokens: int = 0
    # Prompt-cache telemetry — non-zero cache_read across turns confirms the
    # system-prompt + snapshot prefix is being reused (VISION.md §6.2).
    cache_read_input_tokens: int = 0
    cache_creation_input_tokens: int = 0


class ChatResponse(BaseModel):
    answer: str
    model: str
    usage: ChatUsage
    # Ordered transcript of what happened this turn: text / tool_call / artifact
    # events. The frontend renders tool chips and charts from these; `answer` is
    # the final text (used for history). See conversation.answer_question.
    events: list[dict] = Field(default_factory=list)


class AnalyzeRequest(BaseModel):
    """Engine-computed facts for the Compare tab's AI analysis (from Core)."""

    facts: dict
