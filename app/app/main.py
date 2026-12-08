"""Item catalogue demo service.

A deliberately small FastAPI application used to demonstrate the full
code -> container -> CI -> IaC -> Kubernetes -> GitOps -> monitoring path.
"""

from __future__ import annotations

import os
from datetime import UTC, datetime
from itertools import count
from threading import Lock
from typing import Annotated

from fastapi import FastAPI, HTTPException, status
from prometheus_fastapi_instrumentator import Instrumentator
from pydantic import BaseModel, Field, StringConstraints

APP_VERSION = os.getenv("APP_VERSION", "dev")
GIT_SHA = os.getenv("GIT_SHA", "unknown")


class ItemCreate(BaseModel):
    """Payload accepted when creating an item."""

    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=120)]
    price: float = Field(ge=0, description="Unit price, must be non-negative")


class Item(ItemCreate):
    """Stored item, including server-assigned identifiers."""

    id: int
    created_at: datetime


class ItemStore:
    """Thread-safe in-memory item store.

    Data is process-local and intentionally ephemeral: this service exists to
    exercise the deployment pipeline, not to be a real database.
    """

    def __init__(self) -> None:
        self._items: dict[int, Item] = {}
        self._ids = count(1)
        self._lock = Lock()

    def list(self) -> list[Item]:
        with self._lock:
            return list(self._items.values())

    def add(self, payload: ItemCreate) -> Item:
        with self._lock:
            item = Item(
                id=next(self._ids),
                created_at=datetime.now(tz=UTC),
                **payload.model_dump(),
            )
            self._items[item.id] = item
            return item

    def get(self, item_id: int) -> Item | None:
        with self._lock:
            return self._items.get(item_id)

    def clear(self) -> None:
        with self._lock:
            self._items.clear()
            self._ids = count(1)


def create_app() -> FastAPI:
    """Build the FastAPI application.

    Exposed as a factory so tests can create isolated instances with a fresh
    in-memory store.
    """
    application = FastAPI(
        title="Items API",
        description="Demo service for the gitops-platform-demo pipeline.",
        version=APP_VERSION,
    )
    store = ItemStore()
    application.state.store = store

    Instrumentator().instrument(application).expose(application, endpoint="/metrics")

    @application.get("/health", tags=["ops"])
    def health() -> dict[str, str]:
        """Liveness/readiness probe used by Kubernetes."""
        return {"status": "ok", "version": APP_VERSION, "commit": GIT_SHA}

    @application.get("/api/items", response_model=list[Item], tags=["items"])
    def list_items() -> list[Item]:
        return store.list()

    @application.post(
        "/api/items",
        status_code=status.HTTP_201_CREATED,
        response_model=Item,
        tags=["items"],
    )
    def create_item(payload: ItemCreate) -> Item:
        return store.add(payload)

    @application.get("/api/items/{item_id}", response_model=Item, tags=["items"])
    def get_item(item_id: int) -> Item:
        item = store.get(item_id)
        if item is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Item not found")
        return item

    return application


app = create_app()
