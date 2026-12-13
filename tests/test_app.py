import json
import logging

import pytest
from fastapi.testclient import TestClient
from prometheus_client import REGISTRY

from app.config import load_settings
from app.logging_config import JsonFormatter
from app.main import create_app


@pytest.fixture
def client(monkeypatch):
    monkeypatch.setenv("APP_VERSION", "9.9.9")
    with TestClient(create_app()) as test_client:
        yield test_client


def sample(name, **labels):
    return REGISTRY.get_sample_value(name, labels) or 0.0


def test_root(client):
    response = client.get("/")
    assert response.status_code == 200
    assert response.json() == {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": "9.9.9",
    }


def test_health(client):
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "healthy"}


def test_metrics_exposes_required_series(client):
    client.get("/")
    client.get("/missing")
    response = client.get("/metrics")
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/plain")
    for name in (
        "http_requests_total",
        "http_errors_total",
        "http_request_duration_seconds_bucket",
    ):
        assert name in response.text


def test_request_and_latency_are_counted(client):
    labels = {"method": "GET", "path": "/"}
    requests = sample("http_requests_total", status="200", **labels)
    observations = sample("http_request_duration_seconds_count", **labels)

    client.get("/")

    assert sample("http_requests_total", status="200", **labels) == requests + 1
    assert sample("http_request_duration_seconds_count", **labels) == observations + 1


def test_unknown_path_counts_as_error_with_bounded_label(client):
    labels = {"method": "GET", "path": "unmatched", "status": "404"}
    before = sample("http_errors_total", **labels)

    assert client.get("/random-123").status_code == 404

    assert sample("http_errors_total", **labels) == before + 1


def test_unhandled_exception_returns_500_and_is_counted():
    app = create_app()

    @app.get("/boom")
    async def boom():
        raise RuntimeError("boom")

    labels = {"method": "GET", "path": "/boom", "status": "500"}
    before = sample("http_errors_total", **labels)

    assert TestClient(app).get("/boom").status_code == 500
    assert sample("http_errors_total", **labels) == before + 1


def test_settings_from_environment(monkeypatch):
    monkeypatch.setenv("PORT", "9000")
    monkeypatch.setenv("LOG_LEVEL", "debug")
    monkeypatch.setenv("APP_ENV", "staging")
    settings = load_settings()
    assert (settings.port, settings.log_level, settings.environment) == (9000, "DEBUG", "staging")


@pytest.mark.parametrize(("name", "value"), [("PORT", "70000"), ("LOG_LEVEL", "loud")])
def test_invalid_settings_are_rejected(monkeypatch, name, value):
    monkeypatch.setenv(name, value)
    with pytest.raises(ValueError, match=name):
        load_settings()


def test_log_line_is_json():
    record = logging.LogRecord("app", logging.INFO, __file__, 1, "hello", None, None)
    record.status = 200
    entry = json.loads(JsonFormatter("test").format(record))
    assert entry["message"] == "hello"
    assert entry["environment"] == "test"
    assert entry["status"] == 200
