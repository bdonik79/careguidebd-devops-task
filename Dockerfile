# ---- Stage 1: build the virtual environment ----
FROM python:3.13.15-alpine3.24 AS builder

WORKDIR /build
# Copy only the requirements first so this layer stays cached when code changes.
COPY requirements.txt .
RUN python -m venv /opt/venv \
    && /opt/venv/bin/pip install --no-cache-dir -r requirements.txt \
    && /opt/venv/bin/pip uninstall -y pip

# ---- Stage 2: minimal runtime ----
FROM python:3.13.15-alpine3.24 AS runtime

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PORT=8080 \
    LOG_LEVEL=INFO \
    APP_ENV=production

# pip is not needed at runtime; removing it reduces the attack surface.
RUN python -m pip uninstall -y pip \
    && addgroup -S -g 10001 app \
    && adduser -S -D -H -u 10001 -G app app

WORKDIR /srv
COPY --from=builder /opt/venv /opt/venv
COPY app ./app

# Per-build metadata goes last so it does not invalidate the layers above.
ARG APP_VERSION=1.0.0
ARG VCS_REF=unknown
ARG BUILD_DATE=unknown

LABEL org.opencontainers.image.title="devops-task" \
      org.opencontainers.image.description="DevOps assessment web service" \
      org.opencontainers.image.version="${APP_VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.created="${BUILD_DATE}"

ENV APP_VERSION="${APP_VERSION}"

# A numeric UID lets Kubernetes verify runAsNonRoot.
USER 10001:10001

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
    CMD ["sh", "-c", "wget -q -O /dev/null http://127.0.0.1:$PORT/health || exit 1"]

# Exec form: Python is PID 1 and receives SIGTERM directly.
CMD ["python", "-m", "app"]
