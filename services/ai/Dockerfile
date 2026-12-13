# Aumora AI Intelligence Service — Python/FastAPI + Anthropic SDK.
# Built and deployed by Coolify as one more service block in the repo's
# docker-compose.yaml, on the external `coolify` network (internal only).
# Consumes the Portfolio Snapshot from Core and narrates it via Claude — it
# never computes portfolio numbers itself (ROADMAP.md M3, VISION.md §6.1).

FROM python:3.12-slim

WORKDIR /app
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1

# Dependencies first for layer caching.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app

# Non-root runtime user (mirrors the Rails + analytical image convention).
RUN useradd --create-home --uid 1000 appuser
USER 1000:1000

EXPOSE 8001

HEALTHCHECK --interval=30s --timeout=10s --start-period=40s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://localhost:8001/health')" || exit 1

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8001"]
