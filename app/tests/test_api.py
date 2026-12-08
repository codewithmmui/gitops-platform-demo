from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

from app.main import create_app


@pytest.fixture()
def client() -> TestClient:
    """Fresh app (and therefore fresh in-memory store) per test."""
    app = create_app()
    with TestClient(app) as test_client:
        yield test_client
    app.state.store.clear()


def test_health_reports_status(client: TestClient) -> None:
    response = client.get("/health")

    assert response.status_code == 200
    body = response.json()
    assert body["status"] == "ok"
    assert "version" in body
    assert "commit" in body


def test_items_list_starts_empty(client: TestClient) -> None:
    response = client.get("/api/items")

    assert response.status_code == 200
    assert response.json() == []


def test_create_item_returns_created_entity(client: TestClient) -> None:
    response = client.post("/api/items", json={"name": "widget", "price": 9.99})

    assert response.status_code == 201
    body = response.json()
    assert body["id"] == 1
    assert body["name"] == "widget"
    assert body["price"] == 9.99
    assert body["created_at"]


def test_created_items_are_listed_in_order(client: TestClient) -> None:
    client.post("/api/items", json={"name": "first", "price": 1.0})
    client.post("/api/items", json={"name": "second", "price": 2.0})

    items = client.get("/api/items").json()

    assert [item["name"] for item in items] == ["first", "second"]
    assert [item["id"] for item in items] == [1, 2]


def test_get_item_by_id(client: TestClient) -> None:
    created = client.post("/api/items", json={"name": "gadget", "price": 3.5}).json()

    response = client.get(f"/api/items/{created['id']}")

    assert response.status_code == 200
    assert response.json()["name"] == "gadget"


def test_get_missing_item_returns_404(client: TestClient) -> None:
    response = client.get("/api/items/999")

    assert response.status_code == 404
    assert response.json()["detail"] == "Item not found"


@pytest.mark.parametrize(
    "payload",
    [
        {"name": "   ", "price": 1.0},
        {"name": "ok", "price": -0.01},
        {"price": 1.0},
        {"name": "ok"},
    ],
)
def test_create_item_rejects_invalid_payload(client: TestClient, payload: dict) -> None:
    response = client.post("/api/items", json=payload)

    assert response.status_code == 422


def test_metrics_endpoint_exposes_prometheus_data(client: TestClient) -> None:
    client.get("/api/items")

    response = client.get("/metrics")

    assert response.status_code == 200
    assert "http_requests_total" in response.text


def test_stores_are_isolated_between_apps() -> None:
    first = create_app()
    second = create_app()

    with TestClient(first) as first_client:
        first_client.post("/api/items", json={"name": "only-in-first", "price": 1.0})

    with TestClient(second) as second_client:
        assert second_client.get("/api/items").json() == []
