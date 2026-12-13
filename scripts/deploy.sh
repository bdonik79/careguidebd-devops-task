#!/usr/bin/env bash
# Runs ON the EC2 instance. Replaces the app container and rolls back to the
# previous image if the new one fails the smoke test.
# Usage: deploy.sh <image:tag> <expected-version>
set -euo pipefail

IMAGE=${1:?usage: deploy.sh <image:tag> <expected-version>}
VERSION=${2:?usage: deploy.sh <image:tag> <expected-version>}

# Per-instance settings (written by the bootstrap script), if present.
ENV_FILE=${ENV_FILE:-/etc/devops-task.env}
if [[ -f $ENV_FILE ]]; then
  # shellcheck source=/dev/null
  source "$ENV_FILE"
fi

NAME=devops-task
HOST_PORT=${HOST_PORT:-80}
APP_ENV=${APP_ENV:-production}
LOG_GROUP=${LOG_GROUP:-}
RETRIES=${RETRIES:-15}
DELAY=${DELAY:-2}

run_container() {
  local args=(
    --detach --name "$NAME"
    --restart unless-stopped
    --publish "${HOST_PORT}:8080"
    --env "APP_ENV=${APP_ENV}"
    --memory 256m --cpus 0.5
    --read-only --tmpfs /tmp
    --cap-drop ALL --security-opt no-new-privileges
  )
  if [[ -n $LOG_GROUP ]]; then
    args+=(
      --log-driver awslogs
      --log-opt "awslogs-region=${AWS_REGION:?AWS_REGION is required with LOG_GROUP}"
      --log-opt "awslogs-group=${LOG_GROUP}"
    )
  fi
  docker rm --force "$NAME" >/dev/null 2>&1 || true
  docker run "${args[@]}" "$1" >/dev/null
}

# Succeeds when /health answers and, if a version is given, / reports it.
smoke_test() {
  local expected=${1:-} url="http://127.0.0.1:${HOST_PORT}" attempt
  for ((attempt = 1; attempt <= RETRIES; attempt++)); do
    if curl -fsS --max-time 3 "$url/health" >/dev/null 2>&1; then
      if [[ -z $expected ]] ||
        curl -fsS --max-time 3 "$url/" | grep -qF "\"version\":\"${expected}\""; then
        return 0
      fi
    fi
    sleep "$DELAY"
  done
  return 1
}

previous=$(docker inspect --format '{{.Config.Image}}' "$NAME" 2>/dev/null || true)

# Pull before touching the running container: a failed pull changes nothing.
docker pull "$IMAGE"

echo "Deploying $IMAGE (previous: ${previous:-none})"
if run_container "$IMAGE" && smoke_test "$VERSION"; then
  echo "Deployment succeeded: version $VERSION"
  docker image prune --all --force --filter "until=168h" >/dev/null || true
  exit 0
fi

echo "Smoke test failed for $IMAGE" >&2
docker logs --tail 50 "$NAME" >&2 || true

if [[ -z $previous ]]; then
  echo "No previous image to roll back to" >&2
  docker rm --force "$NAME" >/dev/null 2>&1 || true
  exit 1
fi

echo "Rolling back to $previous" >&2
if run_container "$previous" && smoke_test; then
  echo "Rollback succeeded" >&2
else
  echo "Rollback FAILED, manual action needed" >&2
fi
# The pipeline must show red even when the rollback worked.
exit 1
