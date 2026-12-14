#!/usr/bin/env bash
# Sends normal requests and some 404s so the dashboards have data.
# Usage: generate-traffic.sh [seconds]
set -euo pipefail

URL=${URL:-http://localhost:8080}
end=$((SECONDS + ${1:-120}))

while ((SECONDS < end)); do
  curl -s -o /dev/null --max-time 2 "$URL/" || true
  if ((RANDOM % 4 == 0)); then
    curl -s -o /dev/null --max-time 2 "$URL/does-not-exist" || true
  fi
  sleep 0.2
done
