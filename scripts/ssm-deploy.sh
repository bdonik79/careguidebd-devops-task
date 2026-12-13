#!/usr/bin/env bash
# Runs on the GitHub runner. Sends deploy.sh to the instance through SSM,
# waits for it to finish and passes its result back to the pipeline.
set -euo pipefail

: "${INSTANCE_ID:?}" "${IMAGE:?}" "${VERSION:?}"

script=$(base64 -w0 "$(dirname "$0")/deploy.sh")
params=$(jq -cn \
  --arg write "echo $script | base64 -d > /tmp/deploy.sh" \
  --arg run "bash /tmp/deploy.sh '$IMAGE' '$VERSION'" \
  '{commands: [$write, $run], executionTimeout: ["300"]}')

command_id=$(aws ssm send-command \
  --instance-ids "$INSTANCE_ID" \
  --document-name AWS-RunShellScript \
  --comment "Deploy $VERSION" \
  --parameters "$params" \
  --query Command.CommandId --output text)
echo "SSM command: $command_id"

status=Pending
for _ in $(seq 1 90); do
  sleep 5
  status=$(aws ssm get-command-invocation \
    --command-id "$command_id" --instance-id "$INSTANCE_ID" \
    --query Status --output text 2>/dev/null || echo Pending)
  case $status in
    Pending | InProgress | Delayed) ;;
    *) break ;;
  esac
done

for stream in StandardOutputContent StandardErrorContent; do
  aws ssm get-command-invocation \
    --command-id "$command_id" --instance-id "$INSTANCE_ID" \
    --query "$stream" --output text || true
done

echo "Final status: $status"
[[ $status == Success ]]
