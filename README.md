# VetCare Platform

VetCare is a booking app for vet services (vaccination, grooming, surgery, dental, check-ups and more).
The app is small on purpose. The point of this project is the **platform** around it: an internal developer
platform on Amazon EKS that shows eight areas of modern platform engineering.

| # | Area | Where to look |
|---|------|---------------|
| 1 | Platform foundation (Terraform, remote state, OIDC CI) | `infra/terraform`, `scripts/up.sh`, `.github/workflows/terraform.yml` |
| 2 | Internal developer platform (Backstage golden paths) | `backstage/`, `gitops/charts/service` |
| 3 | GitOps (Argo CD, drift repair, canary + auto rollback, EKS + AKS) | `gitops/platform`, `gitops/multicluster` |
| 4 | Supply chain security (SBOM, Trivy, Cosign, SLSA, Kyverno) | `.github/workflows/app-ci.yml`, `gitops/policies` |
| 5 | FinOps (Karpenter Spot + Graviton, VPA, OpenCost, budgets) | `gitops/nodes-and-storage`, `gitops/tenants` |
| 6 | Observability / SRE (OpenTelemetry, Prometheus, Grafana, Tempo, Loki, SLO burn rates, DORA) | `gitops/platform/values.yaml`, `gitops/cluster-config` |
| 7 | AI in delivery (PR review, Terraform plan review, incident drafts) | `.github/scripts/ai_review.py`, `app/incident-summarizer` |
| 8 | Resilience (Velero, cross-region RDS backups, chaos, DR drills) | `scripts/dr-drill.sh`, `demo/` |

The story for demos: a **rabies vaccination drive** makes thousands of pet owners book at the same time.
The platform scales pods (HPA) and nodes (Karpenter, Spot + Graviton), keeps the SLOs green, and shows the cost.

## Documents

1. [docs/01-setup-guide.md](docs/01-setup-guide.md): set everything up and run the pipelines
2. [docs/02-demo-guide.md](docs/02-demo-guide.md): the 8 experiences (resume bullets), how to explain the project, and how to demonstrate each one
3. [docs/kubsetup.md](docs/kubsetup.md): the Kubernetes platform, how teams run apps, and namespace security

## Quick start

```bash
docker compose up --build              # run the app on your laptop: http://localhost:8080
scripts/up.sh dev                      # build the dev environment in AWS (about 45 minutes)
scripts/open-tools.sh dev              # open Argo CD, Grafana, Prometheus, ... on localhost
scripts/status.sh dev                  # what is not working, and why
scripts/down.sh dev                    # delete it again (do this every time you finish)
```

## Folder map

```
app/                  the services (vetcare-api, incident-summarizer)
backstage/            developer portal catalog and golden-path templates
gitops/               everything Argo CD deploys
  platform/           root app: list of all platform components and their install order (waves)
  nodes-and-storage/  wave -1: gp3 disk type + Karpenter node pools (installed first)
  cluster-config/     wave 2: secret store, SLO/cost/DORA alerts, Grafana dashboards, chaos schedule
  policies/           Kyverno admission policies (signed images only, limits, no "latest")
  tenants/teams/      one file per team (namespace, quota, access, budget)
  charts/service/     golden-path Helm chart every team uses
  apps/<name>/        one folder per deployed service
infra/terraform/      AWS: VPC, EKS, RDS, IAM, backups (global + live/<env>)
infra/aks/            optional Azure cluster for the multi-cloud demo
load-test/            k6 vaccination spike
scripts/              up, down, status, open-tools, demos and drills
```
