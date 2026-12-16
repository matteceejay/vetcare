from fastapi.testclient import TestClient

from main import app

client = TestClient(app)

BOOKING = {
    "owner_name": "Ada",
    "owner_email": "ada@example.com",
    "pet_name": "Rex",
    "species": "dog",
    "service_id": "vaccination",
    "start_time": "2027-01-10T10:00:00Z",
}


def test_services_include_core_offers():
    ids = {s["id"] for s in client.get("/api/services").json()}
    assert {"vaccination", "grooming", "surgery"} <= ids


def test_book_and_list():
    res = client.post("/api/appointments", json=BOOKING)
    assert res.status_code == 201
    mine = client.get("/api/appointments", params={"email": "ada@example.com"}).json()
    assert any(a["pet_name"] == "Rex" for a in mine)
    assert client.get("/api/stats").json()["vaccination"] >= 1


def test_rejects_unknown_service():
    assert client.post("/api/appointments", json=BOOKING | {"service_id": "time-travel"}).status_code == 400


def test_rejects_bad_species():
    assert client.post("/api/appointments", json=BOOKING | {"species": "parrot"}).status_code == 422


def test_metrics_exposed():
    client.get("/api/services")
    body = client.get("/metrics").text
    assert 'http_requests_total{method="GET",route="/api/services",status="200"}' in body
