"""Provider selection by config (VISION.md §6.2).

`AI_PROVIDER` picks the adapter; `AI_MODEL` picks the model. Switching either is
an env change — no code change. Adding a provider is one new adapter import here.
"""

from __future__ import annotations

from ..env import env_str
from .base import LLMProvider, LLMProviderError

# Default to the cheapest capable tier for short interactive Q&A; step up via
# AI_MODEL for synthesis-heavy work (briefings, attribution) later. env_str falls
# back to the default when the var is missing OR injected empty (Coolify/compose).
DEFAULT_PROVIDER = env_str("AI_PROVIDER", "anthropic")
DEFAULT_MODEL = env_str("AI_MODEL", "claude-haiku-4-5")


def build_provider(provider: str | None = None, model: str | None = None) -> LLMProvider:
    name = (provider or DEFAULT_PROVIDER).strip().lower()
    model = model or DEFAULT_MODEL

    # Imported lazily so selecting one provider never forces every SDK to be
    # installed — only the chosen adapter's deps need to be present.
    if name == "anthropic":
        from .anthropic_provider import AnthropicProvider

        return AnthropicProvider(model=model)

    if name == "deepseek":
        from .deepseek_provider import DeepSeekProvider

        return DeepSeekProvider(model=model)

    raise LLMProviderError(f"Unknown AI_PROVIDER: {name!r}")
