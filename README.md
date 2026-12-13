# DevOps Task

## Application

| Endpoint | Purpose |
|---|---|
| `GET /` | Message, status and app version |
| `GET /health` | Liveness and readiness check |
| `GET /metrics` | Prometheus metrics: request count, error count (4xx and 5xx), latency histogram |

| Variable | Default | Meaning |
|---|---|---|
| `PORT` | `8080` | Listen port inside the container (Compose fixes it at 8080) |
| `LOG_LEVEL` | `INFO` | `DEBUG`, `INFO`, `WARNING`, `ERROR`, `CRITICAL` |
| `APP_ENV` | `development` (image: `production`, Compose: `local`) | Environment name, added to every log line |
| `APP_VERSION` | `1.0.0` | Version returned by `/` |
| `SHUTDOWN_TIMEOUT` | `10` | Seconds to wait for in-flight requests on SIGTERM |

## Run with Docker Compose

Requires Docker Engine with the Compose plugin.

```sh
docker compose up -d --build
docker compose ps              # STATUS should become "healthy"
curl http://localhost:8080/
curl http://localhost:8080/health
curl http://localhost:8080/metrics
docker compose logs app
docker compose down
```

## Tests and lint

Requires Python 3.13.

```sh
python3 -m venv .venv
. .venv/bin/activate
pip install -r requirements-dev.txt
ruff check . && ruff format --check .
pytest --cov=app --cov-report=term-missing
```

## Image

- Multi-stage build on `python:3.13.15-alpine3.24`
- Runs as UID 10001, with HEALTHCHECK and OCI labels
- Final image size: **TODO** (run `docker image ls devops-task` after building)

## CI/CD

| Workflow | Trigger | What it does |
|---|---|---|
| `ci.yml` | Pull request | ruff, tests with coverage (minimum 80%), hadolint, shellcheck, image build, Trivy scan that fails on CRITICAL |
| `deploy.yml` | Push to `main` | Runs `ci.yml`, builds amd64 and arm64, pushes to GHCR, deploys to EC2 through SSM |

**Tags:** the full commit SHA and `MAJOR.MINOR.RUN_NUMBER` (MAJOR.MINOR from `app/__init__.py`). `latest` is not used.

**Rollback:** `scripts/deploy.sh` remembers the running image, starts the new one and checks `/health` and the reported version. If that fails, it restarts the previous image and the job fails.

### Required configuration

No secrets need to be created. GHCR uses the built-in `GITHUB_TOKEN`, and AWS uses GitHub OIDC.

Set these under Settings > Secrets and variables > Actions > **Variables** (repository level):

| Variable | Meaning |
|---|---|
| `AWS_REGION` | Region of the instance |
| `AWS_DEPLOY_ROLE_ARN` | IAM role that GitHub assumes |
| `EC2_INSTANCE_ID` | Target instance. The deploy job is skipped while this is empty |

Also required:

- The GHCR package must be **public**, so the instance can pull without a stored token.
- The IAM role trust policy must allow the subject `repo:<owner>/<repo>:environment:production`.
- The role needs `ssm:SendCommand` (this instance and `AWS-RunShellScript`) and `ssm:GetCommandInvocation`.
- The instance needs Docker, curl, and a running SSM agent.
