"""${{ values.name }}: ${{ values.description }}"""

from fastapi import FastAPI, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, generate_latest

app = FastAPI(title="${{ values.name }}")
REQUESTS = Counter("http_requests_total", "HTTP requests", ["method", "route", "status"])


@app.middleware("http")
async def count_requests(request: Request, call_next):
    response = await call_next(request)
    route = request.scope.get("route")
    REQUESTS.labels(request.method, route.path if route else "unmatched", str(response.status_code)).inc()
    return response


@app.get("/")
def hello():
    return {"service": "${{ values.name }}", "team": "${{ values.team }}"}


@app.get("/healthz")
def healthz():
    return {"ok": True}


@app.get("/readyz")
def readyz():
    return {"ok": True}


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
