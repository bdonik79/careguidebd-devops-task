"""Entry point: `python -m app`."""

import uvicorn

from app.config import load_settings
from app.logging_config import setup_logging
from app.main import create_app


def main() -> None:
    settings = load_settings()
    setup_logging(settings.log_level, settings.environment)
    # Uvicorn handles SIGTERM: it stops accepting connections, waits for
    # in-flight requests (up to the timeout), then runs the shutdown hooks.
    uvicorn.run(
        create_app(settings),
        host="0.0.0.0",  # noqa: S104 - must be reachable from outside the container
        port=settings.port,
        log_config=None,  # keep our JSON handler
        access_log=False,  # the middleware writes the access log
        timeout_graceful_shutdown=settings.shutdown_timeout,
    )


if __name__ == "__main__":
    main()
