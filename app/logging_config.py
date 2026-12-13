"""Structured JSON logging to stdout."""

import json
import logging
import sys
from datetime import UTC, datetime

# Extra fields that may be attached to a record with `extra={...}`.
EXTRA_FIELDS = ("method", "path", "status", "duration_ms", "version", "port")


class JsonFormatter(logging.Formatter):
    """Render every log record as one JSON object per line."""

    def __init__(self, environment: str) -> None:
        super().__init__()
        self.environment = environment

    def format(self, record: logging.LogRecord) -> str:
        entry = {
            "timestamp": datetime.fromtimestamp(record.created, UTC).isoformat(),
            "level": record.levelname,
            "logger": record.name,
            "message": record.getMessage(),
            "environment": self.environment,
        }
        for field in EXTRA_FIELDS:
            if hasattr(record, field):
                entry[field] = getattr(record, field)
        if record.exc_info:
            entry["exception"] = self.formatException(record.exc_info)
        return json.dumps(entry)


def setup_logging(level: str, environment: str) -> None:
    """Send all logs, including uvicorn's, through the JSON formatter."""
    handler = logging.StreamHandler(sys.stdout)
    handler.setFormatter(JsonFormatter(environment))
    root = logging.getLogger()
    root.handlers = [handler]
    root.setLevel(level)
