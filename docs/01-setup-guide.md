# Document 1: Setup guide

This guide takes you from an empty AWS account to a running platform: Terraform, GitHub Actions,
Argo CD, Prometheus, Grafana, Backstage and the VetCare app. Follow the steps in order.

> **Money warning.** The dev environment costs roughly **$0.50 to $0.70 per hour** while it runs
> (EKS control plane, NAT gateway, 2 system nodes, a small RDS database, a load balancer and a few
> Spot nodes). Always run `scripts/down.sh dev` when you finish. A monthly AWS budget email is set up for you.

---

## 1. Install the tools (one time)

On a Mac:

```bash
brew install awscli terraform kubectl helm k6 gh yq velero argocd cosign trivy
```

| Tool | Why |
|------|-----|
| awscli | talk to AWS |
| terraform (1.10 or newer) | build the infrastructure |
| kubectl, helm | talk to Kubernetes |
| gh | GitHub CLI, used by the DORA script |
| k6 | load test (vaccination spike) |
| velero, argocd, cosign, trivy | demos and checks |
| docker | run the app on your laptop |

Log in to AWS with an identity that has admin rights in your account:

```bash
aws configure        # or: aws sso login --profile <name>; export AWS_PROFILE=<name>
aws sts get-caller-identity
```

---

## 2. Fill in your settings (one time)

Open `config.env` and change at least:

| Setting | Example | Meaning |
|---------|---------|---------|
| `GITHUB_REPO` | `jane/vetcare` | your GitHub repository (owner/name) |
| `AWS_REGION` | `us-east-1` | main region |
| `DR_REGION` | `us-west-2` | where database backups are copied |
| `ALERT_EMAIL` | `you@mail.com` | gets the AWS budget email |
| `CREATE_GITHUB_OIDC_PROVIDER` | `true` | set `false` if your account already has the GitHub OIDC provider |

Then write your repo name into the files that need it:

```bash
scripts/set-repo.sh
```

---

## 3. Push the code to GitHub

Argo CD reads this repository, so it must be on GitHub **before** you build the cluster.

```bash
cd vetcare
git init -b main
git add .
git commit -m "VetCare platform"
gh repo create <your-user>/vetcare --public --source . --push
```

The repo is **public** so Argo CD and Backstage can read it without a password. If you want it private,
add the repo to Argo CD with a token after step 4:
`argocd repo add https://github.com/<you>/vetcare.git --username x --password <github-token>`.

---

## 4. Build the dev environment

```bash
scripts/up.sh dev
```

What happens (about 30 to 45 minutes the first time):

1. Creates an S3 bucket for Terraform state (versioned, private, with S3 native locking).
2. **Global stack:** GitHub OIDC provider, two IAM roles for GitHub Actions (`vetcare-github-terraform`,
   `vetcare-github-ecr`) and a monthly budget alert.
3. **Dev stack:** VPC (3 zones), EKS 1.36, RDS Postgres, IAM roles for add-ons and teams, the Velero
   backup bucket, Karpenter and Argo CD.
4. Argo CD installs everything else from `gitops/platform`. The script waits until all apps are green.
5. The time it took is saved to `scripts/timings.log`. Keep this, it is evidence for the demo.

At the end the script prints how to open each tool.

---

## 5. Connect GitHub Actions to AWS

In GitHub: **Settings > Secrets and variables > Actions**.

**Variables** (Variables tab):

| Name | Value |
|------|-------|
| `AWS_REGION` | same as config.env, e.g. `us-east-1` |
| `AWS_TERRAFORM_ROLE_ARN` | `arn:aws:iam::<account-id>:role/vetcare-github-terraform` |
| `AWS_ECR_ROLE_ARN` | `arn:aws:iam::<account-id>:role/vetcare-github-ecr` |
| `ADMIN_ROLE_ARN` | your own IAM role/user ARN (the one `scripts/up.sh` printed as admin). **Required**, or a pipeline apply would remove your own cluster access. |

Find your account id with `aws sts get-caller-identity --query Account --output text`.
Find your admin ARN with: `source scripts/lib.sh && load_config && admin_arn`.

**Secrets** (Secrets tab):

| Name | Value |
|------|-------|
| `ANTHROPIC_API_KEY` | key from console.anthropic.com (for AI PR reviews) |

No AWS keys are stored in GitHub. Actions log in to AWS with short-lived OIDC tokens.

**Environments** (Settings > Environments): create `dev`, `staging` and `prod`.
On `prod` (and `staging` if you like) turn on **Required reviewers** and add yourself. This is the manual
approval gate for production.

**Workflow permissions** (Settings > Actions > General): choose **Read and write permissions**.
CI commits the new image digest to `gitops/`. If you protect `main` with branch rules, allow
`github-actions[bot]` to push, or the deploy step will fail.

---

## 6. Store the platform secrets in AWS Secrets Manager

The platform reads secrets from AWS Secrets Manager (External Secrets Operator). Create these once:

```bash
# AI incident summaries (team sre)
aws secretsmanager create-secret --name teams/sre/anthropic-api-key --secret-string '{"api_key":"sk-ant-..."}'
# lets the incident summarizer open GitHub issues (fine-grained token: Issues read/write on your repo)
aws secretsmanager create-secret --name teams/sre/github-token --secret-string '{"token":"github_pat_..."}'
# lets Backstage read the catalog and open PRs (fine-grained token: Contents + Pull requests read/write)
aws secretsmanager create-secret --name platform/backstage-github-token --secret-string '{"token":"github_pat_..."}'
# optional, only if enable_datadog = true in the tfvars
aws secretsmanager create-secret --name platform/datadog-api-key --secret-string '{"api_key":"..."}'
```

Rule for teams: a team's secrets must live under `teams/<team-namespace>/...`. The golden-path chart
refuses anything else.

---

## 7. First pipeline run: build and deploy VetCare

1. GitHub > **Actions > app-ci > Run workflow** (branch `main`).
2. The workflow runs tests, builds an amd64 + arm64 image, creates a CycloneDX SBOM, scans with Trivy,
   signs with Cosign (keyless), adds SLSA provenance, and commits the image digest to
   `gitops/apps/<app>/values-dev.yaml`.
3. Argo CD sees the commit and deploys. The database and user are created automatically.
4. Get the public address:

```bash
kubectl -n vetcare get ingress vetcare-api -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'; echo
```

Open `http://<that-hostname>` (it can take 2 to 3 minutes before the load balancer answers).

From now on every push to `app/**` on `main` does this automatically.

---

## 8. Open the tools

Run each command in its own terminal and keep it open.

| Tool | Command | URL | Login |
|------|---------|-----|-------|
| Argo CD | `kubectl -n argocd port-forward svc/argocd-server 8080:80` | http://localhost:8080 | user `admin`, password below |
| Grafana | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80` | http://localhost:3000 | user `admin`, password below |
| Prometheus | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9091:9090` | http://localhost:9091 | none |
| Alertmanager | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093:9093` | http://localhost:9093 | none |
| OpenCost | `kubectl -n opencost port-forward svc/opencost 9090:9090` | http://localhost:9090 | none |
| Argo Rollouts | `kubectl -n argo-rollouts port-forward svc/argo-rollouts-dashboard 3100:3100` | http://localhost:3100 | none |
| Backstage (dev only) | `kubectl -n backstage port-forward svc/backstage 7007:7007` | http://localhost:7007 | Enter as guest |

Passwords:

```bash
# Argo CD
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
# Grafana
kubectl -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

In Grafana look in **Dashboards** for: *VetCare - Vaccination spike*, *SLOs and error budget*, *DORA and FinOps*.
Traces are under **Explore > Tempo**, logs under **Explore > Loki**.

---

## 9. The Terraform pipeline

File: `.github/workflows/terraform.yml`

| When | What it does |
|------|--------------|
| Pull request touching `infra/terraform` or `gitops/tenants/teams` | fmt + validate, `terraform plan` for dev, then Claude reviews the diff and the plan and comments on the PR |
| Merge to `main` | applies to dev |
| Actions > terraform > Run workflow | plan, apply or destroy for dev, staging or prod (with approval if you set reviewers) |

Try it: change `system_node_count` in `infra/terraform/live/envs/dev.tfvars` in a branch, open a PR, and watch the plan and the AI review appear.

---

## 10. Staging and production

Build them with the script or the pipeline:

```bash
scripts/up.sh staging        # or Actions > terraform > Run workflow (staging, apply)
scripts/up.sh prod
```

Move a tested image forward with **Actions > promote > Run workflow** (`from: dev`, `to: staging`, then
`from: staging`, `to: prod`). It verifies the signature and SLSA provenance before it writes the digest.

Differences between environments are only in `infra/terraform/live/envs/<env>.tfvars`:

| Setting | dev | staging | prod |
|---------|-----|---------|------|
| NAT gateways | 1 | 1 | 3 (one per zone) |
| RDS | t4g.micro, single zone | t4g.micro | t4g.small, Multi-AZ |
| Cross-region DB backups | yes | no | yes |
| Kyverno | Audit (reports) | Enforce (blocks) | Enforce (blocks) |
| Backstage, chaos | on | chaos only | off |

Running all three at the same time costs about 3x. For demos, dev is usually enough.

---

## 11. Optional: Azure AKS (multi-cloud GitOps)

```bash
az login
cd infra/aks
terraform init
terraform apply -var subscription_id=<your-azure-subscription-id>
$(terraform output -raw get_credentials)

argocd login localhost:8080 --username admin --password <argocd-password> --insecure   # with the port-forward open
argocd cluster add vetcare-aks --name aks --label cloud=azure
kubectl --context vetcare-dev apply -f ../../gitops/multicluster/aks.yaml
```

AKS pulls the image from GHCR (CI pushes a copy there). If the package is private, make it public:
GitHub > your profile > Packages > vetcare/vetcare-api > Package settings > Change visibility.

Remove it with `terraform destroy -var subscription_id=...` in `infra/aks`.

---

## 12. Shut down (save money)

```bash
scripts/down.sh dev              # one environment
scripts/down.sh dev --all        # also the global stack (GitHub roles, budget)
```

The script first removes what Kubernetes created in AWS (load balancers, Karpenter nodes, disks),
then runs `terraform destroy`. The small state bucket is kept.

Check that nothing is left: AWS console > **EC2** (instances, load balancers, volumes), **RDS**, **VPC**, **NAT gateways**.

---

## 13. Run the app on your laptop

```bash
docker compose up --build                       # http://localhost:8080
VETCARE_PORT=18080 docker compose up --build    # if port 8080 is busy
```

Tests: `cd app/vetcare-api && pip install -r requirements.txt pytest httpx && pytest`

---

## 14. Troubleshooting

| Problem | What to check |
|---------|---------------|
| An Argo CD app stays **OutOfSync** or **Degraded** | Open it in the Argo CD UI and read the error. Many apps wait for another app's CRDs; they retry by themselves for about 10 minutes. Click **Sync** to retry now. |
| `vetcare-api` app shows nothing | CI has not written an image yet. Run step 7. |
| Pods **Pending** for a long time | `kubectl -n kube-system logs deploy/karpenter`. Usually a Spot capacity or service-quota limit. Ask AWS for a higher "Running On-Demand/Spot" vCPU limit. |
| No load balancer address | `kubectl -n kube-system logs deploy/aws-load-balancer-controller` |
| `ExternalSecret` shows **SecretSyncedError** | the secret in step 6 is missing or has a different name or field |
| Kyverno blocks a signed image in staging/prod | `cosign verify <image> --certificate-oidc-issuer https://token.actions.githubusercontent.com --certificate-identity-regexp 'github.com/<you>/vetcare'` should pass. Then `kubectl -n kyverno logs deploy/kyverno-admission-controller`. While debugging, set `kyverno_mode = "Audit"` in the tfvars and run `scripts/tf.sh <env> apply`. |
| AI review step fails | `ANTHROPIC_API_KEY` secret missing |
| `up.sh` says the OIDC provider already exists | set `CREATE_GITHUB_OIDC_PROVIDER=false` in config.env |
| `down.sh` fails on VPC delete | rerun `scripts/down.sh dev`; it sweeps leftover load balancers, security groups and disks |

---

## 15. Versions used

Checked in December 2026. Update them in one place when you rebuild later.

| Component | Version | Set in |
|-----------|---------|--------|
| Kubernetes (EKS) | 1.36 | `infra/terraform/live/variables.tf` |
| Karpenter | 1.15.4 | same file |
| Argo CD chart | 10.20.12 (Argo CD 3.6) | same file |
| Platform charts (Kyverno 1.20, kube-prometheus-stack, Loki, Tempo, OTel, OpenCost, Velero, ...) | see file | `gitops/platform/values.yaml` |
| Terraform AWS modules | eks 21.x, vpc 6.x, eks-pod-identity 2.x | `infra/terraform/modules/*` |
| Python app | Python 3.14, FastAPI | `app/*/requirements.txt` |
