import importlib

from app.env import env_int, env_str


def test_env_str_falls_back_when_blank_or_missing(monkeypatch):
    monkeypatch.delenv("X_AI", raising=False)
    assert env_str("X_AI", "anthropic") == "anthropic"      # absent
    monkeypatch.setenv("X_AI", "")
    assert env_str("X_AI", "anthropic") == "anthropic"      # injected empty
    monkeypatch.setenv("X_AI", "   ")
    assert env_str("X_AI", "anthropic") == "anthropic"      # whitespace only
    monkeypatch.setenv("X_AI", " deepseek ")
    assert env_str("X_AI", "anthropic") == "deepseek"       # trimmed


def test_env_int_tolerates_blank_and_garbage(monkeypatch):
    monkeypatch.delenv("X_TOK", raising=False)
    assert env_int("X_TOK", 4096) == 4096                   # absent
    monkeypatch.setenv("X_TOK", "")
    assert env_int("X_TOK", 4096) == 4096                   # the prod crash case
    monkeypatch.setenv("X_TOK", "notanint")
    assert env_int("X_TOK", 4096) == 4096                   # garbage
    monkeypatch.setenv("X_TOK", "2048")
    assert env_int("X_TOK", 4096) == 2048                   # valid override


def test_conversation_module_imports_with_empty_max_tokens(monkeypatch):
    # The exact production failure: AI_MAX_TOKENS injected as "" must not crash import.
    monkeypatch.setenv("AI_MAX_TOKENS", "")
    import app.conversation as conv
    importlib.reload(conv)
    assert conv.MAX_TOKENS == 8000
