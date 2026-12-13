"""Neutral LLM boundary — the provider-agnostic interface (VISION.md §6.2).

Conversation and (later) tool-orchestration code targets *these* types only; no
provider SDK type may leak past a concrete adapter. Switching model AND provider
(Anthropic / OpenAI / Google / local / …) is then an `AI_PROVIDER` + `AI_MODEL`
env change — adding a provider is one new adapter file, with zero caller changes.

The request/response shape is deliberately minimal but tool-ready: `tools` on the
request and `tool_calls` on the response are carried now so the slice-2 tool loop
slots in without reshaping the contract.
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass, field


@dataclass
class SystemBlock:
    """A system-prompt segment. `cache=True` marks a prompt-cache breakpoint after
    it; adapters whose provider lacks caching simply ignore the flag (no-op)."""

    text: str
    cache: bool = False


@dataclass
class ToolResult:
    """The output of a tool call, fed back to the model on the next turn."""

    tool_call_id: str
    content: str  # JSON-serialized tool output


@dataclass
class Message:
    """A conversation turn. Plain turns set `content`; the agentic loop also uses:
    an assistant turn carrying `tool_calls`, then a `role="tool"` turn carrying the
    matching `tool_results`. Adapters translate these into each provider's shape."""

    role: str  # "user" | "assistant" | "tool"
    content: str = ""
    tool_calls: list[ToolCall] = field(default_factory=list)
    tool_results: list[ToolResult] = field(default_factory=list)


@dataclass
class ToolSpec:
    """A tool the model may call — neutral JSON-schema shape; the adapter maps it
    onto each provider's tool-calling format."""

    name: str
    description: str
    input_schema: dict


@dataclass
class ToolCall:
    """A model request to invoke a tool (returned by the provider)."""

    id: str
    name: str
    input: dict


@dataclass
class Usage:
    input_tokens: int = 0
    output_tokens: int = 0
    # Prompt-cache telemetry; adapters without caching leave these at 0.
    cache_read_input_tokens: int = 0
    cache_creation_input_tokens: int = 0


@dataclass
class LLMRequest:
    system: list[SystemBlock]
    messages: list[Message]
    tools: list[ToolSpec] = field(default_factory=list)
    max_tokens: int = 4096


@dataclass
class LLMResponse:
    text: str = ""
    tool_calls: list[ToolCall] = field(default_factory=list)
    model: str = ""
    usage: Usage = field(default_factory=Usage)


class LLMProviderError(Exception):
    """Provider-neutral failure (misconfiguration, auth, rate-limit, overload,
    upstream 5xx). Adapters translate their SDK's errors into this so callers
    never catch a provider-specific exception type."""


class LLMProvider(ABC):
    """The seam every adapter implements. Callers depend on this, never on a SDK."""

    @property
    @abstractmethod
    def model(self) -> str:
        """The active model id (for telemetry / the service metadata endpoint)."""

    @abstractmethod
    def generate(self, request: LLMRequest) -> LLMResponse:
        """One completion. Raises LLMProviderError on any provider failure."""
