"""Snapshot-in-context narration, with prompt caching — provider-agnostic.

Slice 1 walking skeleton (ROADMAP.md M3): a single stateless completion. No tools
yet — the model answers from the condensed snapshot held in context. Tool use
(calling Rails analytics back) lands next, on top of this same neutral boundary.

This module targets the neutral `LLMProvider` interface (app/llm) only — it never
imports a provider SDK. Switching model AND provider is an `AI_PROVIDER` +
`AI_MODEL` env change (VISION §6.2). Keep it that way: build neutral `LLMRequest`s
and read neutral `LLMResponse`s; all SDK specifics live behind the adapter.

Prompt caching is a prefix match (render order tools -> system -> messages), so
stable content goes first with cache breakpoints, volatile content last:
  - block 1: the frozen clarity-not-advice system prompt (shared across every
    request / portfolio / user)
  - block 2: the portfolio snapshot (stable within a conversation; the effective
    breakpoint, since snapshots are large enough to clear the cache minimum)
  - messages: history + the new question (volatile — reprocessed each turn)
The adapter maps `SystemBlock(cache=True)` to its provider's cache mechanism (or
no-ops it where unsupported).
"""

import hashlib
import json
import re
from collections import OrderedDict
from collections.abc import Callable, Generator, Iterator
from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import TimeoutError as FutureTimeout

from .env import env_int
from .llm import LLMProvider, LLMRequest, Message, SystemBlock, ToolResult
from .prompts import SYSTEM_PROMPT
from .schemas import ChatMessage, ChatRequest, ChatResponse, ChatUsage
from .tools import TOOL_SPECS, ToolContext, execute_tool

# Per-answer output cap. Model/provider selection lives in app/llm (config-driven).
# Thorough multi-tool reviews ran into 4096 (answers cut off mid-sentence).
MAX_TOKENS = env_int("AI_MAX_TOKENS", 8000)
# Cap on tool round-trips per question, so a misbehaving model can't loop forever.
# On the final round tools are withheld, forcing a textual answer (see below).
MAX_TOOL_ROUNDS = env_int("AI_MAX_TOOL_ROUNDS", 5)
# While a model call or tool runs (often 20s+), emit a `ping` this often so the
# connection never goes quiet: proxies and iOS drop silent HTTP streams.
HEARTBEAT_SECONDS = env_int("AI_HEARTBEAT_SECONDS", 10)


def _with_heartbeat(fn: Callable, *args) -> Generator[dict, None, object]:
    """Run fn(*args) in a worker thread, yielding `ping` events until it returns
    (use with `result = yield from _with_heartbeat(...)`). Exceptions propagate."""
    with ThreadPoolExecutor(max_workers=1) as pool:
        future = pool.submit(fn, *args)
        while True:
            try:
                return future.result(timeout=HEARTBEAT_SECONDS)
            except FutureTimeout:
                yield {"type": "ping"}


# ---- conversation memory -------------------------------------------------
# Each answer carries a compact digest of its tool results (`context` on the
# done event), which the client stores and sends back with that turn, so a
# follow-up can reuse the figures instead of calling the tools again.
TOOL_NOTE_CHARS = env_int("AI_TOOL_NOTE_CHARS", 1500)
CONTEXT_CHARS = env_int("AI_CONTEXT_CHARS", 5000)
# Long chats: past this many characters of history, older turns are replaced by
# a summary and only the most recent KEEP_RECENT messages are sent verbatim.
# The cut point moves in steps of SUMMARY_STEP messages, so the summarized
# prefix stays identical for several turns and its summary is served from cache.
HISTORY_MAX_CHARS = env_int("AI_HISTORY_MAX_CHARS", 30000)
KEEP_RECENT = env_int("AI_HISTORY_KEEP_RECENT", 6)
SUMMARY_STEP = 6
SUMMARY_MAX_TOKENS = 700
_SUMMARY_CACHE: OrderedDict[str, str] = OrderedDict()
_SUMMARY_CACHE_SIZE = 256

SUMMARY_PROMPT = (
    "Summarize this earlier part of a conversation between a portfolio owner and "
    "their analyst assistant, for the assistant's own memory. Keep: what the owner "
    "asked and wanted, decisions and preferences they stated, scenarios or changes "
    "discussed (and whether accepted), and the key figures the answers relied on "
    "(with dates). Drop pleasantries and formatting. At most 250 words, plain bullets."
)


def _tool_note(name: str, args: dict, content: str) -> str:
    args_json = json.dumps(args or {}, separators=(",", ":"), default=str)
    body = content if len(content) <= TOOL_NOTE_CHARS else content[:TOOL_NOTE_CHARS] + "…"
    return f"{name}({args_json}) -> {body}"


def _with_context(m: ChatMessage) -> str:
    # Only for the summarizer's transcript; the chat itself gets tool data via
    # _earlier_tool_data_block (inline blocks were echoed back by the model).
    if m.role != "assistant" or not m.context:
        return m.content
    return f"{m.content}\n[tool data: {m.context[:CONTEXT_CHARS]}]"


def _earlier_tool_data_block(history: list[ChatMessage]) -> str | None:
    """Tool results behind earlier answers, as one reference block (system)."""
    entries = []
    question = ""
    for m in history:
        if m.role == "user":
            question = m.content
        elif m.context:
            entries.append(f"- For \"{question[:120]}\":\n{m.context[:CONTEXT_CHARS]}")
    if not entries:
        return None
    body = "\n".join(entries[-6:])  # the most recent answers' data is what follow-ups need
    return (
        "EARLIER TOOL RESULTS — data you fetched for earlier answers in this "
        "conversation. Reuse these figures for follow-ups instead of calling the same "
        "tool again (unless fresh data or another period is needed). Reference only: "
        "never quote this block or its raw JSON.\n\n"
        f"{body}"
    )


_TOOL_DATA_RE = re.compile(r"\s*<tool_data>.*?(</tool_data>|\Z)", re.DOTALL)


def _clean(text: str) -> str:
    """Strip echoed reference blocks (older history format) from model output."""
    return _TOOL_DATA_RE.sub("", text).rstrip() if "<tool_data>" in text else text


def _history_chars(history: list[ChatMessage]) -> int:
    return sum(len(m.content) + len(m.context or "") for m in history)


def _transcript(history: list[ChatMessage]) -> str:
    return "\n\n".join(f"{m.role.upper()}: {_with_context(m)}" for m in history)


def _summarize(provider: LLMProvider, older: list[ChatMessage]) -> str:
    key = hashlib.sha256(_transcript(older).encode()).hexdigest()
    if key in _SUMMARY_CACHE:
        _SUMMARY_CACHE.move_to_end(key)
        return _SUMMARY_CACHE[key]
    response = provider.generate(
        LLMRequest(
            system=[SystemBlock(SUMMARY_PROMPT)],
            messages=[Message("user", _transcript(older))],
            max_tokens=SUMMARY_MAX_TOKENS,
        )
    )
    summary = (response.text or "").strip()
    if summary:
        _SUMMARY_CACHE[key] = summary
        if len(_SUMMARY_CACHE) > _SUMMARY_CACHE_SIZE:
            _SUMMARY_CACHE.popitem(last=False)
    return summary


def _history_messages(
    history: list[ChatMessage], provider: LLMProvider
) -> Generator[dict, None, list[Message]]:
    """Prior turns as model messages; long chats get their older part summarized."""
    cut = 0
    if _history_chars(history) > HISTORY_MAX_CHARS and len(history) > KEEP_RECENT:
        cut = len(history) - KEEP_RECENT
        cut -= cut % SUMMARY_STEP
        if cut and history[cut].role != "user":  # recent part must open with a question
            cut -= 1
    if cut <= 0:
        return [Message(m.role, m.content) for m in history]

    try:
        summary = yield from _with_heartbeat(_summarize, provider, history[:cut])
    except Exception:  # noqa: BLE001 — a failed summary must not fail the answer
        summary = ""
    note = summary or "(Earlier turns were omitted to keep the conversation short.)"
    head = [
        Message("user", f"[Summary of our earlier conversation]\n{note}"),
        Message("assistant", "Noted — I'll keep that context in mind."),
    ]
    return head + [Message(m.role, m.content) for m in history[cut:]]


def _household_block(household: dict) -> str:
    body = json.dumps(household, sort_keys=True, separators=(",", ":"), default=str)
    return (
        "HOUSEHOLD MEMORY — durable facts you already know about the owner (goals, "
        "risk tolerance, constraints, preferences). Use them to personalize and "
        "avoid re-asking; they persist across sessions.\n\n"
        f"{body}"
    )


def _snapshot_block(snapshot: dict) -> str:
    # Compact (no indent) to minimise tokens — the snapshot is re-sent every turn.
    # sort_keys keeps the serialization deterministic so the cache prefix is
    # byte-stable across turns of a conversation (a silent invalidator otherwise).
    body = json.dumps(snapshot, sort_keys=True, separators=(",", ":"), default=str)
    return (
        "PORTFOLIO SNAPSHOT — computed by the deterministic engine; treat as "
        "ground truth. Every portfolio figure you state must come from here.\n\n"
        f"{body}"
    )


def stream_events(
    req: ChatRequest, provider: LLMProvider, tool_ctx: ToolContext | None = None
) -> Iterator[dict]:
    """Run the agentic loop, yielding transcript events *as they happen* — the
    streaming source of truth (answer_question consumes this too).

    Sequence per turn: optional interim `text`; then for each tool call a
    `tool_call` (emitted *before* execution, so the UI can show it running),
    a `tool_result` once it returns, and an `artifact` if it has a chart; then
    the final `text`; then a terminal `done` carrying model + usage + answer.
    """
    system = [
        SystemBlock(SYSTEM_PROMPT, cache=True),
        SystemBlock(_snapshot_block(req.snapshot), cache=True),
    ]
    # Household memory (when present) goes after the snapshot: it changes rarely, so
    # an update mid-conversation only reprocesses this small block, not the snapshot.
    if req.household:
        system.append(SystemBlock(_household_block(req.household), cache=True))

    # Earlier answers' tool data: after the cached blocks (it grows each turn).
    tool_data = _earlier_tool_data_block(req.history)
    if tool_data:
        system.append(SystemBlock(tool_data))

    messages = yield from _history_messages(req.history, provider)
    messages.append(Message("user", req.question))
    notes: list[str] = []

    usage = ChatUsage()
    final_text = ""
    model = provider.model
    for round_no in range(MAX_TOOL_ROUNDS + 1):
        # Withhold tools on the last round so the model must answer in text — this
        # is what guarantees the loop terminates with a narrated response.
        offer_tools = tool_ctx is not None and round_no < MAX_TOOL_ROUNDS
        request = LLMRequest(
            system=system,
            messages=messages,
            tools=TOOL_SPECS if offer_tools else [],
            max_tokens=MAX_TOKENS,
        )
        response = yield from _with_heartbeat(provider.generate, request)
        _accumulate(usage, response.usage)
        model = response.model or model

        text = _clean(response.text or "")
        if text:
            final_text = text
            yield {"type": "text", "content": text}

        if not response.tool_calls:
            break

        messages.append(Message("assistant", response.text, tool_calls=response.tool_calls))
        results = []
        for tc in response.tool_calls:
            yield {"type": "tool_call", "id": tc.id, "name": tc.name, "args": tc.input}
            outcome = yield from _with_heartbeat(execute_tool, tc.name, tc.input, tool_ctx)
            results.append(ToolResult(tc.id, outcome.content))
            notes.append(_tool_note(tc.name, tc.input, outcome.content))
            yield {"type": "tool_result", "id": tc.id, "ok": True}
            if outcome.kind:
                yield {
                    "type": "artifact",
                    "id": tc.id,
                    "kind": outcome.kind,
                    "data": outcome.artifact,
                }
        messages.append(Message("tool", tool_results=results))

    yield {
        "type": "done",
        "model": model,
        "answer": final_text,
        # Stored by the client with this answer and sent back in its history.
        "context": "\n".join(notes)[:CONTEXT_CHARS] or None,
        "usage": {
            "input_tokens": usage.input_tokens,
            "output_tokens": usage.output_tokens,
            "cache_read_input_tokens": usage.cache_read_input_tokens,
            "cache_creation_input_tokens": usage.cache_creation_input_tokens,
        },
    }


def answer_question(
    req: ChatRequest, provider: LLMProvider, tool_ctx: ToolContext | None = None
) -> ChatResponse:
    """Non-streaming variant: drain the event stream into one ChatResponse.

    Keeps a single loop implementation; the transcript matches the streamed one
    minus the control events (tool_result is dropped; done becomes the envelope).
    """
    events: list[dict] = []
    model = ""
    answer = ""
    usage = ChatUsage()
    for ev in stream_events(req, provider, tool_ctx):
        if ev["type"] == "done":
            model, answer = ev["model"], ev["answer"]
            usage = ChatUsage(**ev["usage"])
        elif ev["type"] not in ("tool_result", "ping"):
            events.append(ev)
    return ChatResponse(answer=answer, model=model, usage=usage, events=events)


def _accumulate(total: ChatUsage, delta) -> None:
    """Sum a round's token usage into the running total (tool loops span rounds)."""
    total.input_tokens += delta.input_tokens
    total.output_tokens += delta.output_tokens
    total.cache_read_input_tokens += delta.cache_read_input_tokens
    total.cache_creation_input_tokens += delta.cache_creation_input_tokens
