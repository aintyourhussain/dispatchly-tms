FROM node:22-slim AS web
WORKDIR /build
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci
COPY frontend/ ./
RUN npm run build

FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 \
    DISPATCHLY_ENV=production DISPATCHLY_AUTH_MODE=supabase \
    UVICORN_HOST=0.0.0.0

WORKDIR /app
COPY requirements.txt .
RUN python -m pip install --no-cache-dir -r requirements.txt

COPY *.py ./
COPY static/ ./static/
COPY data/ ./data/
COPY --from=web /build/dist ./frontend/dist/

USER 10001:10001
EXPOSE 8000
CMD ["sh", "-c", "exec python -m uvicorn app:app --port \"${PORT:-${UVICORN_PORT:-8000}}\""]
