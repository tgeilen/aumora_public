"""Anthropic adapter — the first concrete `LLMProvider` (VISION.md §6.2).

This is the *only* module that imports the Anthropic SDK. It translates neutral
requests into Messages-API calls (normalizing prompt caching and tool schemas)
and maps the response back to neutral types, so nothing provider-specific leaks
to callers. A new provider is a sibling file implementing the same interface.
"""

from __future__ import annotations

import anthropic

from .base import (
    LLMProvider,
    LLMProviderError,
    LLMRequest,
    LLMResponse,
    Message,
    SystemBlock,
    ToolCall,
    ToolSpec,
    Usage,
)

# Anthropic's only cache mode today. Kept here (not in neutral code) because it is
# a provider-specific normalization detail behind the adapter.
_CACHE_CONTROL = {"type": "ephemeral"}


class AnthropicProvider(LLMProvider):
    def __init__(self, model: str, client: anthropic.Anthropic | None = None):
        self._model = model
        # `client` is injectable so tests run offline; in prod we construct it
        # here, reading ANTHROPIC_API_KEY from the env. A missing key surfaces as
        # a neutral LLMProviderError, not an SDK type, so callers stay agnostic.
        if client is None:
            try:
                client = anthropic.Anthropic()
            except anthropic.AnthropicError as exc:
                raise LLMProviderError("AI provider not configured") from exc
        self._client = client

    @property
    def model(self) -> str:
        return self._model

    def generate(self, request: LLMRequest) -> LLMResponse:
        kwargs: dict = {
            "model": self._model,
            "max_tokens": request.max_tokens,
            "system": [self._system_block(b) for b in request.system],
            "messages": [self._message(m) for m in request.messages],
        }
        if request.tools:
            kwargs["tools"] = [self._tool(t) for t in request.tools]

        try:
            response = self._client.messages.create(**kwargs)
        except anthropic.AnthropicError as exc:
            # Auth, rate-limit, overload, provider 5xx — all normalized here.
            raise LLMProviderError(str(exc)) from exc

        return self._response(response)

    # ---- neutral -> Anthropic ----

    @staticmethod
    def _system_block(block: SystemBlock) -> dict:
        out = {"type": "text", "text": block.text}
        if block.cache:
            out["cache_control"] = _CACHE_CONTROL
        return out

    @staticmethod
    def _tool(tool: ToolSpec) -> dict:
        return {
            "name": tool.name,
            "description": tool.description,
            "input_schema": tool.input_schema,
        }

    @staticmethod
    def _message(message: Message) -> dict:
        # Tool results come back as a user turn of tool_result blocks (Anthropic
        # has no dedicated "tool" role).
        if message.tool_results:
            return {
                "role": "user",
                "content": [
                    {"type": "tool_result", "tool_use_id": r.tool_call_id, "content": r.content}
                    for r in message.tool_results
                ],
            }
        # An assistant turn that called tools becomes text + tool_use blocks.
        if message.tool_calls:
            content: list[dict] = []
            if message.content:
                content.append({"type": "text", "text": message.content})
            content += [
                {"type": "tool_use", "id": tc.id, "name": tc.name, "input": tc.input}
                for tc in message.tool_calls
            ]
            return {"role": message.role, "content": content}
        return {"role": message.role, "content": message.content}

    # ---- Anthropic -> neutral ----

    @staticmethod
    def _response(response) -> LLMResponse:
        text = "".join(b.text for b in response.content if b.type == "text")
        tool_calls = [
            ToolCall(id=b.id, name=b.name, input=b.input)
            for b in response.content
            if b.type == "tool_use"
        ]
        u = response.usage
        usage = Usage(
            input_tokens=getattr(u, "input_tokens", 0) or 0,
            output_tokens=getattr(u, "output_tokens", 0) or 0,
            cache_read_input_tokens=getattr(u, "cache_read_input_tokens", 0) or 0,
            cache_creation_input_tokens=getattr(u, "cache_creation_input_tokens", 0) or 0,
        )
        return LLMResponse(text=text, tool_calls=tool_calls, model=response.model, usage=usage)
