# StrixCharts - single container. The built frontend (web/) is already in the repo, so no Node stage is needed.
FROM python:3.13-slim

ENV PYTHONUNBUFFERED=1 PIP_NO_CACHE_DIR=1
WORKDIR /app

COPY requirements.txt .
RUN pip install -r requirements.txt

# README.md is required: the in-app Help page renders it
COPY server ./server
COPY web ./web
COPY README.md LICENSE ./

# all downloaded days, live trades and your drawings live here -> mount a volume
VOLUME /app/data
EXPOSE 8765

# Why not "python -m server"? That entry point is hard-wired to 127.0.0.1. Running uvicorn directly binds all
# interfaces INSIDE the container (the compose file publishes nothing to the internet except through Caddy).
# --workers 1 is REQUIRED: jobs, the live hub and the order book are in-memory singletons.
CMD ["python", "-m", "uvicorn", "server.app:app", "--host", "0.0.0.0", "--port", "8765", "--workers", "1", "--log-level", "warning"]
