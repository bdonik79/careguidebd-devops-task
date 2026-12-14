#!/usr/bin/env bash
# Calls a URL repeatedly and counts failures, to prove a rollout had no downtime.
# Usage: check-availability.sh [url] [seconds]
set -euo pipefail

URL=${1:-http://devops-task.localhost:8081/}
DURATION=${2:-60}

total=0
failed=0
end=$((SECONDS + DURATION))
while ((SECONDS < end)); do
  total=$((total + 1))
  if ! body=$(curl -fsS --max-time 2 "$URL" 2>/dev/null); then
    failed=$((failed + 1))
    body=FAILED
  fi
  echo "$(date +%T) $body"
  sleep 0.2
done

echo "requests=$total failed=$failed"
((failed == 0))
