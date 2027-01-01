FROM python:3.14-slim AS build
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

FROM python:3.8.0-slim-buster
RUN useradd --uid 10001 --no-create-home app
WORKDIR /app
COPY --from=build /install /usr/local
COPY main.py .
COPY static ./static
USER 10001
ENV PYTHONUNBUFFERED=1 \
    OTEL_SERVICE_NAME=vetcare-api \
    OTEL_TRACES_EXPORTER=otlp \
    OTEL_METRICS_EXPORTER=none \
    OTEL_LOGS_EXPORTER=none \
    OTEL_PYTHON_LOG_CORRELATION=true
EXPOSE 8080
# opentelemetry-instrument adds tracing for FastAPI and Postgres without code changes
CMD ["opentelemetry-instrument", "uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8080", "--no-access-log"]
