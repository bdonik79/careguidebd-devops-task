"""Configuration, read only from environment variables."""

import os
from dataclasses import dataclass

from app import __version__

LOG_LEVELS = ("CRITICAL", "ERROR", "WARNING", "INFO", "DEBUG")


@dataclass(frozen=True)
class Settings:
    port: int
    log_level: str
    environment: str
    version: str
    shutdown_timeout: int


def load_settings() -> Settings:
    """Build settings from the environment and fail fast on invalid values."""
    port = int(os.getenv("PORT", "8080"))
    if not 1 <= port <= 65535:
        raise ValueError(f"PORT must be between 1 and 65535, got {port}")

    log_level = os.getenv("LOG_LEVEL", "INFO").upper()
    if log_level not in LOG_LEVELS:
        raise ValueError(f"LOG_LEVEL must be one of {LOG_LEVELS}, got {log_level}")

    return Settings(
        port=port,
        log_level=log_level,
        environment=os.getenv("APP_ENV", "development"),
        version=os.getenv("APP_VERSION", __version__),
        shutdown_timeout=int(os.getenv("SHUTDOWN_TIMEOUT", "10")),
    )
