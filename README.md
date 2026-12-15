# DevOps Task

A small FastAPI service taken from source code to a containerised, tested, deployed and observable state: Docker, GitHub Actions, Terraform on AWS, Kubernetes, Prometheus/Grafana/Loki and a health check script.

## Contents

[Prerequisites](#prerequisites) · [Architecture](#architecture) · [Application](#application) · [Docker Compose](#run-with-docker-compose) · [Tests](#tests-and-lint) · [CI/CD](#cicd) · [Terraform](#terraform-aws) · [Kubernetes](#kubernetes-k3d) · [Observability](#observability) · [Health script](#system-health-script) · [Design decisions](#design-decisions) · [Deployment and rollback](#deployment-and-rollback-strategy) · [Security](#security-considerations) · [Cost](#monthly-aws-cost-estimate) · [Improvements](#what-i-would-improve-with-more-time) · [AI usage](#use-of-ai-tools)

## Prerequisites

| Task | Needed |
|---|---|
| Run the app and monitoring | Git, Docker Engine with the Compose plugin, curl. A Linux host is assumed |
| Tests and lint | Python 3.13 |
| Terraform | Terraform 1.10+, AWS CLI v2 (2.32+ for `aws login`), an AWS account |
| Kubernetes | k3d, kubectl |
| CI/CD | A GitHub repository with Actions enabled |

```sh
git clone https://github.com/OWNER/devops-task.git
cd devops-task
```

## Architecture

### Delivery to EC2

```mermaid
flowchart LR
  dev[Developer] -->|push branch, open PR| pr[CI: lint, test, coverage,<br/>hadolint, shellcheck, Trivy]
  pr -->|merge to main| gate[CI runs again]
  gate --> build[Build amd64 + arm64]
  build --> reg[(GHCR<br/>SHA and version tags)]
  build --> ssm[Deploy job<br/>OIDC role, SSM]
  ssm --> ec2[EC2: deploy.sh]
  reg -->|docker pull| ec2
  ec2 --> smoke{Smoke test passes?}
  smoke -->|yes| ok[New version runs]
  smoke -->|no| rb[Previous image restarted,<br/>pipeline fails]
  ec2 --> cw[(CloudWatch Logs)]
```

### Kubernetes

```mermaid
flowchart LR
  img[docker build] -->|k3d image import| dep[Deployment<br/>2 to 5 pods]
  kz[kubectl apply -k] --> dep
  cm[ConfigMap + Secret] --> dep
  user[Client] --> ing[Traefik Ingress] --> svc[Service] --> dep
  hpa[HPA: CPU 70%] --> dep
```

### Observability

```mermaid
flowchart LR
  app[App] -->|/metrics| prom[(Prometheus<br/>+ alert rules)]
  node[Node Exporter<br/>host] --> prom
  cad[cAdvisor<br/>containers] --> prom
  app -->|stdout JSON| alloy[Alloy] --> loki[(Loki)]
  prom --> graf[Grafana :3000]
  loki --> graf
  user[Operator] --> graf
```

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

Requires Docker Engine with the Compose plugin. This starts the app and the whole monitoring stack.

```sh
cp .env.example .env           # set GRAFANA_ADMIN_PASSWORD
docker compose up -d --build
docker compose ps              # the app should become "healthy"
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
- Final image size: **94.3 MB** on disk, **23 MB** compressed content (`docker image ls devops-task`)

```text
IMAGE               ID             DISK USAGE   CONTENT SIZE   EXTRA
devops-task:1.0.0   536deecfc30c       94.3MB           23MB
devops-task:1.0.1   5aa6423c75bf       94.3MB           23MB
```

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
- The IAM role trust policy must match this repository and the `production` environment. Terraform creates it; repositories created after 15 July 2026 use `repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:production`.
- The role needs `ssm:SendCommand` (this instance and `AWS-RunShellScript`) and `ssm:GetCommandInvocation`.
- The instance needs Docker, curl, and a running SSM agent.

### CI/CD run results

Push to `main`, commit `b97d958`: all CI gates and the multi-arch build and push succeeded. Total test coverage was 85%. The **Deploy to EC2 job was skipped** because no AWS instance is configured.

![Workflow summary](docs/screenshots/ci-summary.png)

![Lint, test and coverage](docs/screenshots/ci-test.png)

![Dockerfile and shell lint](docs/screenshots/ci-lint.png)

![Image build and Trivy scan](docs/screenshots/ci-scan.png)

![Multi-arch build and push](docs/screenshots/ci-publish.png)

## Terraform (AWS)

Requires Terraform 1.10 or newer and AWS CLI credentials from a temporary login.

| Path | Purpose |
|---|---|
| `terraform/bootstrap/` | Once per account: S3 state bucket and GitHub OIDC provider |
| `terraform/` | EC2, security group, IAM roles, CloudWatch log group |
| `terraform/envs/` | Variables and state key for staging and production |

```sh
cd terraform/bootstrap
terraform init && terraform apply

cd ..
# First edit envs/staging.tfvars and envs/staging.s3.tfbackend
terraform init -reconfigure -backend-config=envs/staging.s3.tfbackend
terraform plan -var-file=envs/staging.tfvars -out=staging.tfplan
terraform apply staging.tfplan
terraform destroy -var-file=envs/staging.tfvars
```

Always run `init -reconfigure` with the matching backend file before switching environments.

GitHub numeric IDs: `curl -s https://api.github.com/repos/OWNER/REPO`, using the top-level `id` and `owner.id`.

## Kubernetes (k3d)

Requires Docker, k3d and kubectl. k3d includes Traefik (Ingress) and metrics-server (needed by the HPA).

```sh
k3d cluster create devops --agents 2 -p "8081:80@loadbalancer"   # 1 server, 2 agents
docker build -t devops-task:1.0.0 .
k3d image import devops-task:1.0.0 -c devops

cp k8s/secret.env.example k8s/secret.env   # edit the value
kubectl apply -k k8s/
kubectl -n devops-task rollout status deployment/devops-task
curl http://devops-task.localhost:8081/
kubectl -n devops-task get pods,svc,ingress,hpa
```

If the host name does not resolve: `curl -H "Host: devops-task.localhost" http://localhost:8081/`.
Without Ingress: `kubectl -n devops-task port-forward svc/devops-task 8082:80`.

### Zero-downtime update and rollback

Run `bash scripts/check-availability.sh http://devops-task.localhost:8081/ 180` in a second terminal, then:

```sh
docker build --build-arg APP_VERSION=1.0.1 -t devops-task:1.0.1 .
k3d image import devops-task:1.0.1 -c devops
kubectl -n devops-task set image deployment/devops-task app=devops-task:1.0.1
kubectl -n devops-task rollout status deployment/devops-task
kubectl -n devops-task rollout history deployment/devops-task
kubectl -n devops-task rollout undo deployment/devops-task
kubectl -n devops-task rollout status deployment/devops-task
```

How downtime is avoided: `maxUnavailable: 0`, a readiness probe, a `preStop` sleep while the pod is removed from the Service, and graceful SIGTERM handling.

### Test results

Run on a k3d cluster (1 server, 2 agents) on a Rocky Linux 9 VM. The output below is excerpted from the [full log](docs/evidence/k8s-log.txt).

**Cluster**

```text
NAME                  STATUS   ROLES           AGE   VERSION        INTERNAL-IP   EXTERNAL-IP   OS-IMAGE           KERNEL-VERSION                 CONTAINER-RUNTIME
k3d-devops-agent-0    Ready    <none>          9s    v1.35.5+k3s1   172.18.0.4    <none>        K3s v1.35.5+k3s1   5.14.0-741.22.1.el9_9.x86_64   containerd://2.2.3-k3s1
k3d-devops-agent-1    Ready    <none>          9s    v1.35.5+k3s1   172.18.0.3    <none>        K3s v1.35.5+k3s1   5.14.0-741.22.1.el9_9.x86_64   containerd://2.2.3-k3s1
k3d-devops-server-0   Ready    control-plane   12s   v1.35.5+k3s1   172.18.0.2    <none>        K3s v1.35.5+k3s1   5.14.0-741.22.1.el9_9.x86_64   containerd://2.2.3-k3s1
```

**Deployed resources** (Pods, Service, Ingress, HPA)

```text
NAME                               READY   STATUS    RESTARTS   AGE     IP          NODE                  NOMINATED NODE   READINESS GATES
pod/devops-task-76574d5796-dpg89   1/1     Running   0          2m23s   10.42.2.3   k3d-devops-server-0   <none>           <none>
pod/devops-task-76574d5796-qdrc2   1/1     Running   0          2m23s   10.42.0.4   k3d-devops-agent-0    <none>           <none>

NAME                  TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)   AGE     SELECTOR
service/devops-task   ClusterIP   10.43.116.199   <none>        80/TCP    2m23s   app.kubernetes.io/name=devops-task

NAME                                    CLASS     HOSTS                   ADDRESS                            PORTS   AGE
ingress.networking.k8s.io/devops-task   traefik   devops-task.localhost   172.18.0.2,172.18.0.3,172.18.0.4   80      2m23s

NAME                                              REFERENCE                TARGETS       MINPODS   MAXPODS   REPLICAS   AGE
horizontalpodautoscaler.autoscaling/devops-task   Deployment/devops-task   cpu: 2%/70%   2         5         2          2m23s
```

**Security context:** non-root user and read-only root filesystem

```text
uid=10001(app) gid=10001(app) groups=10001(app)
touch: /test: Read-only file system
command terminated with exit code 1
```

**Resource usage**

```text
NAME                           CPU(cores)   MEMORY(bytes)
devops-task-76574d5796-dpg89   3m           35Mi
devops-task-76574d5796-qdrc2   3m           35Mi
```

**Rolling update, 1.0.0 to 1.0.1**

```text
deployment.apps/devops-task image updated
Waiting for deployment "devops-task" rollout to finish: 0 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
deployment "devops-task" successfully rolled out
NAME                           READY   STATUS        RESTARTS   AGE
devops-task-6d97b9b55c-dgxfv   1/1     Running       0          23s
devops-task-6d97b9b55c-h2gws   1/1     Running       0          11s
devops-task-76574d5796-dpg89   1/1     Terminating   0          2m52s
{"message":"Hello from DevOps Task!","status":"running","version":"1.0.1"}
```

**Rollback with `kubectl rollout undo`, back to 1.0.0**

```text
deployment.apps/devops-task rolled back
Waiting for deployment "devops-task" rollout to finish: 0 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "devops-task" rollout to finish: 1 old replicas are pending termination...
deployment "devops-task" successfully rolled out
deployment.apps/devops-task
REVISION  CHANGE-CAUSE
2         <none>
3         <none>

{"message":"Hello from DevOps Task!","status":"running","version":"1.0.0"}
```

**Availability during the update and the rollback** (no failed requests)

```text
requests=537 failed=0
```

### What would change on EKS

| Area | Local (k3d) | EKS |
|---|---|---|
| Image | Imported into the cluster | Pulled from GHCR or ECR by SHA tag |
| Ingress | Traefik | AWS Load Balancer Controller (ALB), TLS from ACM, DNS in Route 53 |
| Secrets | Generated from a local file | AWS Secrets Manager through External Secrets Operator |
| AWS access from pods | None | EKS Pod Identity or IRSA |
| Scaling | HPA only | metrics-server installed as an add-on, plus Karpenter or Cluster Autoscaler for nodes |
| Availability | One machine | Nodes in several zones, topology spread and a PodDisruptionBudget |
| Logs | `kubectl logs` | Log agent shipping to CloudWatch or Loki |

## Observability

```sh
cp .env.example .env          # set GRAFANA_ADMIN_PASSWORD
docker compose up -d --build
bash scripts/generate-traffic.sh 180
```

Open http://localhost:3000, sign in with the values from `.env`, and open the **DevOps Task** folder. Alert rules are listed under **Alerting**.

The `.env` file is required for every `docker compose` command. The Linux host setup is assumed; see the note on Docker Desktop below.

### Flow

```
app /metrics, node-exporter, cAdvisor --> Prometheus --> Grafana
container logs --> Alloy --> Loki --> Grafana
```

### Retention and labels

- Prometheus: 15 days or 2 GB, whichever is reached first. Loki: 7 days.
- Loki labels: `container`, `service`, `level` (small fixed sets). `path` and `status` are structured metadata: filterable, but they do not create new streams.
- Metric `path` labels use the route template, and unknown URLs become `unmatched`.

### Alerts

| Alert | Threshold | `for` | Reasoning |
|---|---|---|---|
| AppInstanceDown | scrape fails | 1m | About four missed scrapes: ignores one blip or a quick restart |
| HighErrorRate | 5xx above 5% | 5m | 4xx is usually a client mistake; 5 minutes filters short spikes |
| HighLatencyP95 | p95 above 0.5s | 5m | The app normally answers in milliseconds, so 0.5s means something is wrong |
| HostDiskUsageHigh | `/` above 80% | 10m | Leaves time to clean up; disk changes slowly |
| ContainerMemoryNearLimit | above 90% of limit | 5m | An OOM kill is close; 5 minutes ignores short peaks |

The thresholds are starting points and should be tuned against real traffic. Rule tests: `promtool test rules observability/prometheus/tests/alerts_test.yml`.

### Exposure, mounts and privileges

Grafana (3000) is the only monitoring service with a published port. The app's port 8080 is published because the application itself must be reachable.

| Service | Access | Why |
|---|---|---|
| node-exporter | Host network and PID namespace, `/` read-only | Real host interfaces, processes and filesystems. It listens only on 172.30.0.1 |
| cAdvisor | `/`, `/var/run`, `/sys`, `/var/lib/docker`, `/dev/disk` read-only, `/dev/kmsg` | Read cgroups, container metadata and OOM events. Not privileged |
| Alloy | Docker socket | Discover containers and read logs. This is a powerful permission |

Docker Desktop: host metrics describe its Linux VM, and the `rslave` mount option may need to be removed.

### An error spike appears on the Application dashboard. How do you find the cause?

1. In **Error rate**, note the status code and the start time.
2. Drag over the spike to zoom in. Every panel, including logs, follows the same time range.
3. In **Failed requests and app errors**, open a line and read `path`, `status`, `level` and any `exception`.
4. In Explore, narrow down: `{service="app"} | path="/x" | status="500"`.
5. Check **Latency** and **Request rate**: did traffic or response time change too?
6. Check **Containers** and **Host** for memory near its limit, CPU saturation or a full disk.
7. Compare the start time with the last deployment (`version` in the `application started` log). If it matches, roll back.

### Screenshots

**Application** (captured while no traffic was running, so the rate, latency and log panels show no activity)

![Application dashboard](docs/screenshots/application.png)

**Host**

![Host dashboard](docs/screenshots/host.png)

**Containers**

![Containers dashboard](docs/screenshots/containers.png)

## System health script

```sh
bash scripts/system_health.sh --help
bash scripts/system_health.sh --disk 80 --cpu 90 --mem 85
bash scripts/system_health.sh --json
echo $?     # 0 healthy, 1 warning, 2 critical, 3 script or usage error
```

A value above its threshold is a warning; above `--critical` (default 95) it is critical. Load average is reported but has no threshold. The log rotates at 1 MB and keeps 5 old files.

### Run every 5 minutes (systemd)

```sh
sudo install -m 755 scripts/system_health.sh /usr/local/bin/
sudo cp scripts/systemd/system-health.* /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now system-health.timer
systemctl list-timers system-health.timer
journalctl -u system-health.service -n 30
```

Cron alternative: `sudo cp scripts/cron/system-health /etc/cron.d/`.

## Design decisions

| Decision | Chosen | Alternative | Trade-off |
|---|---|---|---|
| Language | Python FastAPI | Go, Node.js | Readable and quick to build. Go would give a much smaller image |
| Base image | Alpine | Distroless | Alpine has a shell and `wget` for health checks and debugging. Distroless has a smaller attack surface but is harder to inspect. Alpine uses musl, so some packages may need compiling |
| Compute | One EC2 instance | ECS, EKS | Cheapest and easiest to follow. No high availability. ECS would add managed rollouts behind a load balancer; EKS is worth it for many services |
| Registry | GHCR, public | ECR, Docker Hub | Uses the built-in token and needs no pull secret. A private image would need ECR or a stored token |
| Remote access | SSM | SSH | No open port and no keys; commands are recorded. Depends on the SSM agent |
| AWS login | OIDC | Access keys | Short-lived credentials limited to one repository and environment |
| State locking | S3 lock file | DynamoDB | One less resource. Needs Terraform 1.10+ |

**Tagging strategy.** The commit SHA identifies the exact source and is what gets deployed. `MAJOR.MINOR.RUN_NUMBER` is the readable version returned by `/`. `latest` is not published.

**Secrets strategy.** The pipeline stores no long-lived secret. Local Grafana credentials come from `.env` and the Kubernetes Secret from `k8s/secret.env`; both files are ignored by Git.

**Log labels.** Only `container`, `service` and `level` are labels, because each has few values. `path` and `status` are structured metadata, so they can be filtered without creating a new stream per value.

## Deployment and rollback strategy

**Release path**

1. Work on a branch and open a pull request. All CI jobs must pass.
2. Merge to `main`. CI runs again, then the image is built and pushed.
3. The deploy job sends `scripts/deploy.sh` to the instance through SSM.
4. The script pulls first, replaces the container, then checks `/health` and the version.

**Automatic rollback:** if the check fails, the previous image is started again and the job is marked failed.

**Manual rollback:** preferred is `git revert` of the bad commit and a merge, which produces a new tested release. In an emergency, open an SSM session or Run Command and run:

```sh
sudo /usr/local/bin/deploy.sh ghcr.io/OWNER/devops-task:<earlier-commit-sha>
```

Use `docker inspect devops-task --format '{{.Config.Image}}'` to see what is running. In Kubernetes, use `kubectl rollout undo`.

**Limits:** the EC2 deployment has a few seconds of downtime, and changing `deploy.sh` or `app_image` in Terraform replaces the instance, which changes `EC2_INSTANCE_ID`.

## Security considerations

| Area | What is in place |
|---|---|
| Secrets | None committed. OIDC for AWS, `GITHUB_TOKEN` for the registry |
| Image | Non-root UID, pinned base image, pip removed, Trivy fails the build on CRITICAL, actions pinned to commit SHAs |
| Runtime | Read-only filesystem, all capabilities dropped, no privilege escalation, memory and CPU limits |
| IAM | Instance role: write its own log group and run the SSM agent. Deploy role: send commands to one instance |
| Host | IMDSv2 required with hop limit 1, encrypted root volume, no SSH |
| Network | Inbound port 80 only, outbound 443 only. Monitoring services stay on an internal network |
| State | S3 bucket with encryption, versioning and public access blocked |

**Known gaps**

- The EC2 service is plain HTTP.
- `/metrics` is reachable by anyone who can reach port 80. Restrict `allowed_http_cidrs` or block it at a proxy.
- Alloy has the Docker socket, which gives control of the host's Docker.
- Grafana is served over HTTP and should not be exposed to the internet as is.
- Only the amd64 image is scanned.

## Monthly AWS cost estimate

Region ap-southeast-1, 730 hours, on-demand, before tax and free tier or credits. These are rough figures: confirm them in the [AWS Pricing Calculator](https://calculator.aws/).

**As built (one production instance)**

| Item | Assumption | USD / month |
|---|---|---|
| EC2 t3.micro | $0.0132 per hour | 9.6 |
| Public IPv4 | $0.005 per hour | 3.7 |
| EBS gp3 | 8 GB | 0.8 |
| CloudWatch Logs | about 2 GB ingested | 1.4 |
| S3 state, data transfer | very small | under 0.5 |
| **Total** | | **about 16** |

A staging environment that runs all month adds about the same again. T3 instances can also charge for extra CPU credits under sustained load.

**Highly available production** (two instances in two zones behind an Application Load Balancer with TLS): roughly **60 USD**, mostly the load balancer, its public addresses and the second instance. The monitoring stack is not included; running it on AWS would need a larger instance.

## What I would improve with more time

1. HTTPS through an ALB and ACM, with `/metrics` not public.
2. Two instances or ECS, for zero-downtime deployment on AWS.
3. Alertmanager with Slack or Discord notifications.
4. Terraform `fmt`, `validate` and plan in CI, and a manual approval before production.
5. Scan the arm64 image, sign images with Cosign and publish an SBOM.
6. Deploy the monitoring stack and ship logs for the AWS and Kubernetes environments, not only locally.
7. Put a Docker socket proxy in front of Alloy.
8. Pin base images by digest and let Renovate or Dependabot update them.

## Use of AI tools

I used Claude (an AI assistant by Anthropic) heavily in this task: it analysed the task document and generated the first version of the application, Dockerfile, workflows, Terraform, Kubernetes manifests, observability configuration, health script and this README.

**What I ran and checked myself** (on a Rocky Linux 9 VM, using an AI-written script for the Kubernetes steps):

- Built the images and created the k3d cluster
- Deployed the manifests and checked the Pods, Service, Ingress and HPA
- Confirmed the container runs as UID 10001 with a read-only root filesystem
- Ran the rolling update and `rollout undo` while sending requests (537 requests, 0 failed)
- Started the Docker Compose monitoring stack
- Pushed to GitHub and checked the workflow run on `main`

## Evidence

- [x] Rolling update and `rollout undo` output: [Kubernetes test results](#test-results)
- [x] Grafana dashboards: [Screenshots](#screenshots)
- [x] CI and image push on `main`: [CI/CD run results](#cicd-run-results)
- [x] Pull request with passing checks (PR #1, all 3 checks passed)

![PR checks](docs/screenshots/pr-checks.png)

- [ ] Successful deploy run (workflow log)
- [ ] `terraform plan` and `apply`
- [ ] CloudWatch log group

**Not tested:** I do not have an AWS account, so `terraform plan/apply`, the EC2 deployment with smoke test and rollback, and CloudWatch Logs have not been run. The code for these is included but unverified.
