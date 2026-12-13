"""Provider-agnostic LLM boundary (VISION.md §6.2).

Public surface: the neutral types + interface, and the config-driven factory.
Callers import from here; only adapters under this package touch a provider SDK.
"""

from .base import (
    LLMProvider,
    LLMProviderError,
    LLMRequest,
    LLMResponse,
    Message,
    SystemBlock,
    ToolCall,
    ToolResult,
    ToolSpec,
    Usage,
)
from .factory import DEFAULT_MODEL, DEFAULT_PROVIDER, build_provider

__all__ = [
    "LLMProvider",
    "LLMProviderError",
    "LLMRequest",
    "LLMResponse",
    "Message",
    "SystemBlock",
    "ToolCall",
    "ToolResult",
    "ToolSpec",
    "Usage",
    "DEFAULT_MODEL",
    "DEFAULT_PROVIDER",
    "build_provider",
]
