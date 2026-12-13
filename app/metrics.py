"""Prometheus metric definitions."""

from prometheus_client import Counter, Histogram

REQUESTS = Counter(
    "http_requests_total",
    "Total HTTP requests.",
    ["method", "path", "status"],
)

ERRORS = Counter(
    "http_errors_total",
    "Total HTTP requests that ended with a 4xx or 5xx status.",
    ["method", "path", "status"],
)

LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency in seconds.",
    ["method", "path"],
    buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0),
)

KNOWN_METHODS = frozenset({"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"})


def observe(method: str, path: str, status: int, duration: float) -> None:
    """Record one finished request."""
    labels = (method, path, str(status))
    REQUESTS.labels(*labels).inc()
    if status >= 400:
        ERRORS.labels(*labels).inc()
    LATENCY.labels(method, path).observe(duration)
