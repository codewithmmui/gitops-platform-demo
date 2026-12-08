# gitops-platform-demo

A small but complete DevOps reference project: a FastAPI service that travels from
`git push` to a running, monitored Kubernetes workload without any manual `kubectl apply`
in the delivery path.

[![CI](https://github.com/codewithmmui/gitops-platform-demo/actions/workflows/ci.yml/badge.svg)](https://github.com/codewithmmui/gitops-platform-demo/actions/workflows/ci.yml)
[![Terraform](https://github.com/codewithmmui/gitops-platform-demo/actions/workflows/terraform.yml/badge.svg)](https://github.com/codewithmmui/gitops-platform-demo/actions/workflows/terraform.yml)
![Python](https://img.shields.io/badge/python-3.12-3776AB?logo=python&logoColor=white)
![FastAPI](https://img.shields.io/badge/FastAPI-0.115-009688?logo=fastapi&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-multi--stage-2496ED?logo=docker&logoColor=white)
![Kubernetes](https://img.shields.io/badge/Kubernetes-1.31-326CE5?logo=kubernetes&logoColor=white)
![Kustomize](https://img.shields.io/badge/Kustomize-overlays-326CE5)
![ArgoCD](https://img.shields.io/badge/GitOps-ArgoCD-EF7B4D?logo=argo&logoColor=white)
![Terraform](https://img.shields.io/badge/Terraform-1.9-844FBA?logo=terraform&logoColor=white)
![Prometheus](https://img.shields.io/badge/Prometheus-metrics-E6522C?logo=prometheus&logoColor=white)
![Grafana](https://img.shields.io/badge/Grafana-dashboard-F46800?logo=grafana&logoColor=white)

## What this demonstrates

| Stage | Tooling | Where |
| --- | --- | --- |
| Code | FastAPI, pytest, ruff | `app/` |
| Container | Multi-stage Dockerfile, non-root, HEALTHCHECK | `app/Dockerfile` |
| CI | GitHub Actions, pytest-cov, Trivy | `.github/workflows/ci.yml` |
| Registry | GitHub Container Registry (`ghcr.io`) | CI job `push` |
| Infrastructure as code | Terraform, terraform-aws-modules | `terraform/` |
| Kubernetes | Kustomize base + dev/prod overlays | `k8s/` |
| GitOps | ArgoCD auto-sync + self-heal | `argocd/` |
| Monitoring | Prometheus, Grafana, ServiceMonitor | `monitoring/` |

## Architecture

```mermaid
flowchart LR
    dev([Developer]) -->|git push / PR| repo[(GitHub repository)]

    subgraph ci[GitHub Actions]
        direction LR
        lint[ruff + pytest<br/>coverage gate] --> build[docker build]
        build --> scan[Trivy<br/>fail on CRITICAL]
        scan --> smoke[container smoke test]
        smoke --> push[push image<br/>ghcr.io:SHORTSHA]
        push --> bump[commit newTag<br/>to overlays/dev]
    end

    repo --> ci
    bump -->|bot commit, skip ci| repo

    repo -->|polls main| argo[ArgoCD Application<br/>auto-sync · prune · self-heal]
    argo -->|renders kustomize| k8s[Kubernetes cluster]
    k8s --> api[Items API<br/>replicas · HPA]
    api -->|/metrics| prom[Prometheus]
    prom --> grafana[Grafana<br/>SLO dashboard]
```

The delivery path is one-way: CI never runs `kubectl`. It publishes an immutable image
and records the desired tag in Git. ArgoCD is the only component that talks to the
cluster, so the Git repository is the source of truth.

### AWS topology (Terraform)

```mermaid
flowchart TB
    subgraph aws[AWS account]
        subgraph vpc[VPC 10.0.0.0/16]
            subgraph pub[Public subnets]
                nat[NAT gateway]
            end
            subgraph priv[Private subnets]
                nodes[EKS managed node group<br/>t3.small × 2]
            end
            eks[EKS control plane<br/>Kubernetes 1.31]
            eks --- nodes
        end
        ecr[(ECR repository<br/>scan on push · immutable tags)]
    end

    nodes -->|pull image| ecr
    nodes -->|egress| nat
```

Two public subnets carry the load balancer and NAT gateway; two private subnets carry the
worker nodes. The ECR repository is provisioned even though the default CI publishes to
GHCR — swapping the registry is a one-line change (see [Using ECR instead of GHCR](#using-ecr-instead-of-ghcr)).

## Repository layout

```text
.
├── app/
│   ├── app/main.py                  # FastAPI service + metrics
│   ├── tests/test_api.py            # 12 pytest cases, 100% coverage
│   ├── Dockerfile                   # multi-stage, non-root UID 10001, HEALTHCHECK
│   ├── requirements.txt
│   ├── requirements-dev.txt
│   └── pyproject.toml               # pytest, coverage and ruff config
├── .github/workflows/
│   ├── ci.yml                       # lint → test → build → scan → push → GitOps bump
│   └── terraform.yml                # fmt, init -backend=false, validate, tflint
├── terraform/
│   ├── versions.tf                  # providers + commented S3/DynamoDB backend
│   ├── main.tf                      # VPC, EKS and ECR
│   ├── variables.tf
│   ├── outputs.tf
│   ├── terraform.tfvars.example
│   └── .tflint.hcl
├── k8s/
│   ├── base/                        # Deployment, Service, HPA, ConfigMap
│   └── overlays/
│       ├── dev/                     # image tag bumped by CI
│       └── prod/                    # pinned tag, 2 replicas, PDB
├── argocd/application.yaml          # ArgoCD Application (dev overlay)
├── monitoring/
│   ├── dashboard.json               # rate, latency and error-rate dashboard
│   └── servicemonitor.yaml          # Prometheus scrape config
├── scripts/
│   ├── local-up.sh                  # kind + ArgoCD + kube-prometheus-stack
│   └── local-down.sh
├── Makefile
└── README.md
```

## How it works

1. **Pull request** — CI runs `ruff` and `pytest` with a 90% coverage gate, builds the
   image, scans it with Trivy and fails on any fixable CRITICAL vulnerability. Nothing is
   published.
2. **Merge to main** — the same build is pushed to
   `ghcr.io/codewithmmui/gitops-platform-demo:<7-char SHA>`, tagged with OCI labels that
   link the image back to its commit.
3. **GitOps bump** — a follow-up job rewrites the single `newTag` line in
   `k8s/overlays/dev/kustomization.yaml` and pushes a commit marked `[skip ci]`.
4. **ArgoCD sync** — the Application watches `main`. It renders the dev overlay, sees a
   new desired state and rolls the Deployment. `selfHeal: true` reverts manual drift;
   `prune: true` removes deleted resources.
5. **Rollout** — Kubernetes performs a zero-downtime rolling update using readiness
   probes, and the HPA scales on CPU.
6. **Observability** — Prometheus scrapes `/metrics` through a ServiceMonitor and Grafana
   renders request rate, latency percentiles and error rate.
7. **Rollback** — revert the tag-bump commit (or `git revert`) and ArgoCD converges back
   to the previous image. No cluster access required.

The workflow is visible in the `git log`: every deploy is a small commit such as
`chore(gitops): deploy a1b2c3d to dev [skip ci]`.

## Run it locally

### Prerequisites

- Docker (running)
- [kind](https://kind.sigs.k8s.io/) ≥ 0.24, `kubectl`, `helm`
- Python 3.12 for the app targets (only for `make install/test`)

### App only

```bash
make install          # create .venv and install dev dependencies
make test             # pytest + coverage (fails below 90%)
make lint             # ruff check + ruff format --check + shellcheck
make build            # docker build -t ghcr.io/codewithmmui/gitops-platform-demo:local app
make run              # serve on http://localhost:8080
```

```bash
curl localhost:8080/health
curl -X POST localhost:8080/api/items \
  -H 'content-type: application/json' \
  -d '{"name":"keyboard","price":49.99}'
curl localhost:8080/api/items
curl localhost:8080/metrics | grep http_requests_total
```

### Full platform on kind

```bash
make local-up
```

This script:

1. creates the `gitops-demo` kind cluster,
2. builds the image at the tag found in the dev overlay and loads it into the cluster,
3. installs metrics-server (needed by the HPA),
4. installs ArgoCD v2.13.2 and registers `argocd/application.yaml`,
5. overrides the ArgoCD kustomize image so the local image is used without a registry,
6. installs `kube-prometheus-stack` 65.5.1 and imports the Grafana dashboard,
7. prints the port-forward commands and the ArgoCD admin password.

Follow the printed commands to open ArgoCD (`https://localhost:8080`), Grafana
(`http://localhost:3000`, admin/admin) and Prometheus (`http://localhost:9090`). The
dashboard is called **Items API - SLO Overview**.

Generate some traffic before looking at the dashboard:

```bash
kubectl -n dev port-forward svc/items-api 8081:80 &
for i in $(seq 1 300); do curl -s localhost:8081/api/items >/dev/null; done
```

Tear everything down with:

```bash
make local-down
```

> **Note:** ArgoCD resolves the Application's `repoURL` from GitHub. The repository must
> be reachable from the kind cluster. The image is still served from the local Docker
> daemon, so no GHCR credentials are needed for the demo.

## Deploy to AWS

Terraform is validated in CI but never applied here — applying creates billable
resources (EKS control plane + NAT gateway). Expect roughly \$100/month if you leave it
running.

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # optional overrides
terraform init                                  # add the S3 backend first if you want remote state
terraform plan -out tfplan
terraform apply tfplan

aws eks update-kubeconfig --region eu-west-1 --name gitops-platform-demo-dev
```

Install ArgoCD and hand it the Application:

```bash
kubectl create namespace argocd
kubectl apply --server-side -n argocd \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/v2.13.2/manifests/install.yaml
kubectl -n argocd rollout status deployment/argocd-server

kubectl apply -f ../argocd/application.yaml
```

The GHCR package must be readable by the cluster. Either make the package public
(GitHub → Packages → `gitops-platform-demo` → Package settings → Change visibility) or
create a pull secret:

```bash
kubectl create namespace dev
kubectl -n dev create secret docker-registry ghcr-auth \
  --docker-server=ghcr.io \
  --docker-username=<github-user> \
  --docker-password=<PAT-with-read:packages>
```

Then reference it from the pod spec (or the default ServiceAccount) as
`imagePullSecrets: [{name: ghcr-auth}]`.

Destroy the stack when finished:

```bash
cd terraform && terraform destroy
```

### Remote state

`terraform/versions.tf` contains a commented `backend "s3"` block. Create the bucket and
lock table (commands are in the comment), uncomment the block, then run
`terraform init -migrate-state`. State locking uses DynamoDB and encryption is enabled.

### Using ECR instead of GHCR

1. Set `IMAGE_NAME` in `.github/workflows/ci.yml` to the `ecr_repository_url` output.
2. Replace the GHCR login step with `aws-actions/configure-aws-credentials` using GitHub
   OIDC (no long-lived keys) and `aws-actions/amazon-ecr-login`.
3. Update `images[].name` in `k8s/base/kustomization.yaml` and both overlays.

## Observability

The app exposes the standard instrumentation metrics:

| Metric | Type | Use |
| --- | --- | --- |
| `http_requests_total{handler,method,status}` | counter | request rate, error rate |
| `http_request_duration_seconds_bucket` | histogram | p50/p90/p95/p99 latency |
| `http_requests_inprogress` | gauge | concurrency |
| `http_response_size_bytes` | summary | payload size |

The Grafana dashboard (`monitoring/dashboard.json`) contains:

- stat panels for request rate, p95 latency, 5xx error rate and available replicas,
- request rate split by status code,
- p50/p90/p99 latency,
- 5xx error-rate percentage over time,
- top handlers by request rate.

PromQL used by the two headline panels:

```promql
# request rate
sum(rate(http_requests_total{namespace=~"$namespace"}[$__rate_interval]))

# error rate (%)
100 * sum(rate(http_requests_total{namespace=~"$namespace",status=~"5.."}[$__rate_interval]))
    / clamp_min(sum(rate(http_requests_total{namespace=~"$namespace"}[$__rate_interval])), 0.0001)
```

The ServiceMonitor lives outside the ArgoCD Application because the
`monitoring.coreos.com` CRDs do not exist until kube-prometheus-stack is installed. In a
real platform, install the Prometheus Operator first, then move the ServiceMonitor into
the overlay so ArgoCD owns it too.

## Security choices

- Container runs as UID/GID 10001 with a read-only root filesystem, all capabilities
  dropped, `allowPrivilegeEscalation: false` and the `RuntimeDefault` seccomp profile.
- The image is built multi-stage, so compilers and build caches never reach the runtime
  layer.
- Trivy blocks merges on fixable CRITICAL vulnerabilities; ECR is configured with
  `scan_on_push` and immutable tags.
- The Deployment, HPA, PDB and probes keep at least one replica available during
  rollouts and disruptions.
- Workflows use an explicit least-privilege `permissions:` block; only the push and
  bump jobs receive `packages: write` / `contents: write`.
- Every GitHub Action is pinned to a full commit SHA with a version comment.
- No AWS credentials exist in this repository. Terraform runs locally or through a
  separately configured OIDC role.

## Manual steps and assumptions

- **Repository:** public, default branch `main`, Actions enabled.
- **Workflow permissions:** Settings → Actions → General → Workflow permissions must be
  **Read and write** so the GitOps job can push the tag bump. If `main` is protected,
  allow `github-actions[bot]` to bypass the rule (or switch the bump to a pull request).
- **GHCR visibility:** the first image push creates a *private* package by default.
  Make it public or configure `imagePullSecrets` as shown above.
- **GHCR package linking:** the OCI label
  `org.opencontainers.image.source` is set by CI so the package links to this repo.
- **Terraform:** requires AWS credentials and a globally unique state bucket name;
  nothing is applied automatically. EKS + NAT gateway costs money.
- **Local demo:** needs Docker with enough memory (4 GB+ recommended) and internet access
  for the ArgoCD/Prometheus charts. The in-memory store is pod-local, so replicas do not
  share items — intentional for this demo.
- **EKS + ArgoCD:** the Application is installed manually once; after that every change
  flows through Git.

## What I learned

<!-- Replace these prompts with your own notes before publishing. -->

- Why GitOps is more than "CI runs kubectl": the desired state is auditable, diffable
  and revertible.
- How a small image-tag commit closes the loop between CI and the cluster.
- Where Kubernetes probes, resource limits and HPA settings actually matter.
- How Trivy and immutable image tags change the security conversation.
- What it takes to make Terraform reproducible: pinned modules, remote state, fmt and
  validate on every PR.
- What the golden signals look like when the workload is only a few pods.

## License

MIT — feel free to fork and adapt.
