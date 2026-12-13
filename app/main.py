"""FastAPI application."""

import logging
import time
from collections.abc import AsyncIterator, Awaitable, Callable
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

from app import metrics
from app.config import Settings, load_settings

logger = logging.getLogger("app")


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or load_settings()

    @asynccontextmanager
    async def lifespan(_: FastAPI) -> AsyncIterator[None]:
        logger.info("application started", extra={"version": settings.version})
        yield
        logger.info("application shutdown complete")

    # Expose only the required endpoints: the interactive docs are switched off.
    app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)

    @app.middleware("http")
    async def record_request(
        request: Request, call_next: Callable[[Request], Awaitable[Response]]
    ) -> Response:
        start = time.perf_counter()
        try:
            response = await call_next(request)
        except Exception:
            logger.exception("unhandled error")
            response = JSONResponse({"detail": "Internal Server Error"}, status_code=500)

        duration = time.perf_counter() - start
        # Use the route template, never the raw URL, to keep label cardinality low.
        route = request.scope.get("route")
        path = getattr(route, "path", "unmatched")
        method = request.method if request.method in metrics.KNOWN_METHODS else "OTHER"
        metrics.observe(method, path, response.status_code, duration)

        # Probes and scrapes run every few seconds, so log them only at DEBUG.
        level = logging.DEBUG if path in ("/health", "/metrics") else logging.INFO
        logger.log(
            level,
            "request completed",
            extra={
                "method": method,
                "path": request.url.path,
                "status": response.status_code,
                "duration_ms": round(duration * 1000, 2),
            },
        )
        return response

    @app.get("/")
    async def root() -> dict[str, str]:
        return {
            "message": "Hello from DevOps Task!",
            "status": "running",
            "version": settings.version,
        }

    @app.get("/health")
    async def health() -> dict[str, str]:
        return {"status": "healthy"}

    @app.get("/metrics")
    async def prometheus_metrics() -> Response:
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    return app
