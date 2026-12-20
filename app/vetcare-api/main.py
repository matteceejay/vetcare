"""VetCare booking API.

Pet owners pick a service (vaccination, grooming, surgery, ...) and book an appointment.
Storage is Postgres when DB_HOST is set, otherwise in memory (handy for local runs and tests).
"""

import logging
import os
import random
import threading
import time
import uuid
from datetime import datetime
from pathlib import Path
from typing import Literal

from fastapi import FastAPI, HTTPException, Request, Response
from fastapi.responses import FileResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from pydantic import BaseModel, EmailStr, Field

class TraceIdDefault(logging.Filter):
    """OpenTelemetry fills otelTraceID; this keeps logging working when tracing is off."""

    def filter(self, record):
        record.otelTraceID = getattr(record, "otelTraceID", "0")
        return True


_handler = logging.StreamHandler()
_handler.addFilter(TraceIdDefault())
# trace_id=... lets Grafana jump from a log line in Loki to the trace in Tempo
logging.basicConfig(
    level=logging.INFO, handlers=[_handler],
    format="%(asctime)s %(levelname)s %(name)s trace_id=%(otelTraceID)s %(message)s",
)
log = logging.getLogger("vetcare")

VERSION = os.getenv("APP_VERSION", "dev")
# Set FAILURE_RATE=0.3 to ship a "bad release" and watch the canary roll back.
FAILURE_RATE = float(os.getenv("FAILURE_RATE", "0"))

SERVICES = [
    {"id": "vaccination", "name": "Vaccination", "price": 45, "minutes": 15, "for": ["dog", "cat"]},
    {"id": "grooming", "name": "Grooming & bath", "price": 60, "minutes": 60, "for": ["dog", "cat"]},
    {"id": "surgery", "name": "Surgery consultation", "price": 120, "minutes": 45, "for": ["dog", "cat"]},
    {"id": "spay-neuter", "name": "Spay / neuter", "price": 250, "minutes": 120, "for": ["dog", "cat"]},
    {"id": "checkup", "name": "Wellness check-up", "price": 55, "minutes": 30, "for": ["dog", "cat"]},
    {"id": "dental", "name": "Dental cleaning", "price": 150, "minutes": 60, "for": ["dog", "cat"]},
    {"id": "microchip", "name": "Microchipping", "price": 35, "minutes": 15, "for": ["dog", "cat"]},
    {"id": "parasite", "name": "Flea, tick & worm treatment", "price": 30, "minutes": 15, "for": ["dog", "cat"]},
    {"id": "nutrition", "name": "Diet & nutrition advice", "price": 40, "minutes": 30, "for": ["dog", "cat"]},
    {"id": "xray-lab", "name": "X-ray & lab tests", "price": 95, "minutes": 30, "for": ["dog", "cat"]},
    {"id": "boarding", "name": "Boarding (per night)", "price": 50, "minutes": 0, "for": ["dog", "cat"]},
    {"id": "emergency", "name": "Emergency care", "price": 200, "minutes": 60, "for": ["dog", "cat"]},
]
SERVICE_IDS = {s["id"] for s in SERVICES}

REQUESTS = Counter("http_requests_total", "HTTP requests", ["method", "route", "status"])
LATENCY = Histogram(
    "http_request_duration_seconds", "HTTP request latency", ["method", "route"],
    buckets=(0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5),
)
BOOKINGS = Counter("vetcare_appointments_total", "Appointments booked", ["service", "species"])


class AppointmentIn(BaseModel):
    owner_name: str = Field(min_length=1, max_length=100)
    owner_email: EmailStr
    pet_name: str = Field(min_length=1, max_length=60)
    species: Literal["dog", "cat"]
    service_id: str
    start_time: datetime


class MemoryStore:
    def __init__(self):
        self.rows, self.lock = [], threading.Lock()

    def ready(self):
        return True

    def add(self, row):
        with self.lock:
            self.rows.append(row)

    def by_email(self, email):
        return [r for r in self.rows if r["owner_email"] == email]

    def counts(self):
        out = {}
        for r in self.rows:
            out[r["service_id"]] = out.get(r["service_id"], 0) + 1
        return out


class PostgresStore:
    COLUMNS = ["id", "owner_name", "owner_email", "pet_name", "species", "service_id", "start_time", "created_at"]

    def __init__(self):
        from psycopg_pool import ConnectionPool

        conninfo = (
            f"host={os.environ['DB_HOST']} dbname={os.environ['DB_NAME']} "
            f"user={os.environ['DB_USER']} password={os.environ['DB_PASSWORD']} "
            f"sslmode={os.getenv('DB_SSLMODE', 'require')} connect_timeout=5"
        )
        self.pool = ConnectionPool(conninfo, min_size=1, max_size=int(os.getenv("DB_POOL_SIZE", "10")), open=True)
        with self.pool.connection() as c:
            # Several pods start at once. "CREATE TABLE IF NOT EXISTS" is not safe to run in parallel in
            # Postgres (duplicate key on pg_type), so pods take turns with a lock that is released at commit.
            c.execute("SELECT pg_advisory_xact_lock(hashtext('vetcare-schema'))")
            c.execute(
                """CREATE TABLE IF NOT EXISTS appointments (
                    id UUID PRIMARY KEY, owner_name TEXT NOT NULL, owner_email TEXT NOT NULL,
                    pet_name TEXT NOT NULL, species TEXT NOT NULL, service_id TEXT NOT NULL,
                    start_time TIMESTAMPTZ NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT now())"""
            )
            c.execute("CREATE INDEX IF NOT EXISTS appointments_email ON appointments (owner_email)")

    def ready(self):
        with self.pool.connection() as c:
            c.execute("SELECT 1")
        return True

    def add(self, row):
        with self.pool.connection() as c:
            c.execute(
                "INSERT INTO appointments (id, owner_name, owner_email, pet_name, species, service_id, start_time, created_at)"
                " VALUES (%s, %s, %s, %s, %s, %s, %s, %s)",
                [row[k] for k in self.COLUMNS],
            )

    def by_email(self, email):
        with self.pool.connection() as c:
            cur = c.execute(
                f"SELECT {', '.join(self.COLUMNS)} FROM appointments WHERE owner_email = %s ORDER BY start_time LIMIT 100",
                [email],
            )
            return [dict(zip(self.COLUMNS, r)) for r in cur.fetchall()]

    def counts(self):
        with self.pool.connection() as c:
            return dict(c.execute("SELECT service_id, count(*) FROM appointments GROUP BY service_id").fetchall())


store = PostgresStore() if os.getenv("DB_HOST") else MemoryStore()
app = FastAPI(title="VetCare", version=VERSION)
STATIC = Path(__file__).parent / "static"


@app.middleware("http")
async def metrics_and_faults(request: Request, call_next):
    start = time.perf_counter()
    if FAILURE_RATE and request.url.path.startswith("/api/") and random.random() < FAILURE_RATE:
        response = Response("injected failure", status_code=500)
    else:
        response = await call_next(request)
    route = request.scope.get("route")
    path = route.path if route else "unmatched"
    if path not in ("/metrics", "/healthz", "/readyz"):
        REQUESTS.labels(request.method, path, str(response.status_code)).inc()
        LATENCY.labels(request.method, path).observe(time.perf_counter() - start)
    return response


@app.get("/", include_in_schema=False)
def home():
    return FileResponse(STATIC / "index.html")


@app.get("/api/info")
def info():
    return {"app": "vetcare-api", "version": VERSION, "storage": type(store).__name__}


@app.get("/api/services")
def services():
    return SERVICES


@app.post("/api/appointments", status_code=201, responses={400: {"description": "Unknown service"}})
def book(appt: AppointmentIn):
    if appt.service_id not in SERVICE_IDS:
        raise HTTPException(400, f"unknown service '{appt.service_id}'")
    row = appt.model_dump() | {"id": uuid.uuid4(), "created_at": datetime.now().astimezone()}
    store.add(row)
    BOOKINGS.labels(appt.service_id, appt.species).inc()
    log.info("booked %s for %s (%s)", appt.service_id, appt.pet_name, appt.species)
    return {"id": str(row["id"]), "status": "confirmed"}


@app.get("/api/appointments")
def my_appointments(email: EmailStr):
    return store.by_email(email)


@app.get("/api/stats")
def stats():
    return store.counts()


@app.get("/healthz", include_in_schema=False)
def healthz():
    return {"ok": True}


@app.get("/readyz", include_in_schema=False)
def readyz():
    try:
        store.ready()
    except Exception as exc:  # database down: stop sending traffic to this pod
        log.warning("not ready: %s", exc)
        raise HTTPException(503, "database unavailable")
    return {"ok": True}


@app.get("/metrics", include_in_schema=False)
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
