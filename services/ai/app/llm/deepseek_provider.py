"""DeepSeek adapter — a second concrete `LLMProvider` (VISION.md §6.2).

DeepSeek exposes an OpenAI-compatible Chat Completions API, so this adapter drives
it through the OpenAI SDK pointed at DeepSeek's base URL. It is the only module
besides the Anthropic adapter that imports a provider SDK; the factory imports it
lazily, so `openai` is only needed when `AI_PROVIDER=deepseek`.

Shape differences from Anthropic, normalized here:
  - System prompt: OpenAI has no separate `system` param, so the neutral
    `SystemBlock`s are folded into one leading `system` message.
  - Prompt caching: DeepSeek caches context **automatically** server-side (no
    per-block `cache_control`), so `SystemBlock.cache` is a no-op; the cache-hit
    count comes back as `usage.prompt_cache_hit_tokens`.
  - Tools: OpenAI function-calling shape (`{"type": "function", "function": …}`).
"""

from __future__ import annotations

import json

from openai import OpenAI, OpenAIError

from ..env import env_str
from .base import (
    LLMProvider,
    LLMProviderError,
    LLMRequest,
    LLMResponse,
    Message,
    ToolCall,
    ToolSpec,
    Usage,
)

# DeepSeek's OpenAI-compatible endpoint; overridable for proxies / self-host.
_DEFAULT_BASE_URL = "https://api.deepseek.com"


class DeepSeekProvider(LLMProvider):
    def __init__(
        self,
        model: str,
        client: OpenAI | None = None,
        *,
        api_key: str | None = None,
        base_url: str | None = None,
    ):
        self._model = model
        # `client` is injectable so tests run offline. In prod we build it here,
        # reading DEEPSEEK_API_KEY explicitly; a missing key surfaces as a neutral
        # LLMProviderError, never an SDK type.
        if client is None:
            api_key = api_key or env_str("DEEPSEEK_API_KEY", "")
            if not api_key:
                raise LLMProviderError("AI provider not configured")
            base_url = base_url or env_str("DEEPSEEK_BASE_URL", _DEFAULT_BASE_URL)
            try:
                client = OpenAI(api_key=api_key, base_url=base_url)
            except OpenAIError as exc:
                raise LLMProviderError("AI provider not configured") from exc
        self._client = client

    @property
    def model(self) -> str:
        return self._model

    def generate(self, request: LLMRequest) -> LLMResponse:
        messages: list[dict] = []
        # Fold all system blocks into a single leading system message (their order
        # is the cache prefix; DeepSeek caches it automatically).
        system_text = "\n\n".join(b.text for b in request.system)
        if system_text:
            messages.append({"role": "system", "content": system_text})
        for m in request.messages:
            messages += self._messages(m)

        kwargs: dict = {
            "model": self._model,
            "max_tokens": request.max_tokens,
            "messages": messages,
        }
        if request.tools:
            kwargs["tools"] = [self._tool(t) for t in request.tools]

        try:
            response = self._client.chat.completions.create(**kwargs)
        except OpenAIError as exc:
            # Auth, rate-limit, overload, provider 5xx — all normalized here.
            raise LLMProviderError(str(exc)) from exc

        return self._response(response)

    # ---- neutral -> OpenAI/DeepSeek ----

    @staticmethod
    def _tool(tool: ToolSpec) -> dict:
        return {
            "type": "function",
            "function": {
                "name": tool.name,
                "description": tool.description,
                "parameters": tool.input_schema,
            },
        }

    @staticmethod
    def _messages(message: Message) -> list[dict]:
        # One neutral "tool" turn fans out to one OpenAI tool message per result.
        if message.tool_results:
            return [
                {"role": "tool", "tool_call_id": r.tool_call_id, "content": r.content}
                for r in message.tool_results
            ]
        # An assistant turn that called tools carries an OpenAI tool_calls array.
        if message.tool_calls:
            return [
                {
                    "role": message.role,
                    "content": message.content or None,
                    "tool_calls": [
                        {
                            "id": tc.id,
                            "type": "function",
                            "function": {"name": tc.name, "arguments": json.dumps(tc.input)},
                        }
                        for tc in message.tool_calls
                    ],
                }
            ]
        return [{"role": message.role, "content": message.content}]

    # ---- OpenAI/DeepSeek -> neutral ----

    @staticmethod
    def _response(response) -> LLMResponse:
        message = response.choices[0].message
        text = message.content or ""
        tool_calls = [
            ToolCall(
                id=tc.id,
                name=tc.function.name,
                input=_arguments(tc.function.arguments),
            )
            for tc in (message.tool_calls or [])
        ]
        u = response.usage
        usage = Usage(
            input_tokens=getattr(u, "prompt_tokens", 0) or 0,
            output_tokens=getattr(u, "completion_tokens", 0) or 0,
            # DeepSeek reports cache hits/misses; map the hit count to our
            # read-tokens field. There is no separate "creation" figure.
            cache_read_input_tokens=getattr(u, "prompt_cache_hit_tokens", 0) or 0,
            cache_creation_input_tokens=0,
        )
        return LLMResponse(
            text=text, tool_calls=tool_calls, model=response.model, usage=usage
        )


def _arguments(raw: str | None) -> dict:
    """Tool-call arguments; output cut off at max_tokens leaves invalid JSON. The
    tool then reports the problem back to the model instead of crashing the turn."""
    try:
        parsed = json.loads(raw or "{}")
    except json.JSONDecodeError:
        return {"_invalid_arguments": (raw or "")[:200]}
    return parsed if isinstance(parsed, dict) else {}
