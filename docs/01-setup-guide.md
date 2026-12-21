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
4. Argo CD installs everything else from `gitops/platform`, in this order (a "wave" starts only when
   the wave before it is healthy):

   | Wave | Apps | Why this order |
   |------|------|----------------|
   | -1 | `nodes-and-storage` | the gp3 disk type and Karpenter node pools. Everything after needs nodes and disks |
   | 0 | load balancer controller, External Secrets, Kyverno, Argo Rollouts, VPA, Prometheus + Grafana | controllers and their CRDs |
   | 1 | Loki, Tempo, OpenTelemetry, OpenCost, Velero, Chaos Mesh, Kyverno policies | need the controllers |
   | 2 | `cluster-config` | secret store, alerts, dashboards, chaos schedule (uses CRDs from waves 0 and 1) |
   | 3 | `tenants`, `backstage` | team namespaces and the developer portal |
   | 4 | `team-apps` | every folder in `gitops/apps/` |

5. The script waits up to 40 minutes until every app is **Synced + Healthy**.
   - Success: the time it took is saved to `scripts/timings.log`. Keep this, it is evidence for the demo.
   - Not ready in time: the script stops with an error and shows which apps are stuck (fix the one with
     the lowest wave first, see section 14). Running `scripts/up.sh dev` again is safe.

Check the result at any time:

```bash
scripts/status.sh dev
```

It checks, in order: the cluster exists, kubectl can reach it, every Argo CD app is Synced + Healthy,
no pod is stuck. While `up.sh` is still running it says `status: CREATING`: that is normal, kubectl
only works once the cluster is `ACTIVE` (10 to 15 minutes after the start). Expected end state: `none, every app is Synced + Healthy` and `none` for stuck pods.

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

1. GitHub > **Actions > app-ci > Run workflow** (branch `main`). A manual run always builds every app.
   Open the run and check that the jobs **test** and **build** ran (green). If they show as skipped
   (grey), no image was built and nothing will deploy.
2. The workflow runs tests, builds an amd64 + arm64 image, creates a CycloneDX SBOM, scans with Trivy,
   signs with Cosign (keyless), adds SLSA provenance, and commits the image digest to
   `gitops/apps/<app>/values-dev.yaml`.
3. Argo CD sees the commit and deploys. The database and user are created automatically.
4. Get the public address:

```bash
kubectl -n vetcare get ingress vetcare-api -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'; echo
```

Open `http://<that-hostname>` (it can take 2 to 3 minutes before the load balancer answers).

From now on every push that changes `app/**` on `main` does this automatically. A push that only changes
docs or `gitops/` does not build an image; use **Run workflow** when you need a fresh build.

Check that VetCare is running:

```bash
kubectl -n vetcare get rollout,pods,ingress
```

Expected: rollout `vetcare-api` is `Healthy`, at least 2 pods are `1/1 Running`, and the ingress has an address.

---

## 8. Open the tools

One command opens every tool on your laptop. Keep its terminal open; **Ctrl-C** closes them all.

```bash
scripts/open-tools.sh dev
```

It first refreshes kubectl's address and certificate for the cluster (every rebuild creates a new
cluster with a new address and a new certificate), then checks each service exists, starts the
port-forwards, reconnects any that drop, and prints the passwords.

| Tool | URL | Login |
|------|-----|-------|
| Argo CD | http://localhost:8090 | user `admin`, password printed by the script |
| Grafana | http://localhost:3000 | user `admin`, password printed by the script |
| Prometheus | http://localhost:9091 | none |
| Alertmanager | http://localhost:9093 | none |
| OpenCost | http://localhost:9090 | none |
| Argo Rollouts | http://localhost:3100 | none |
| Backstage (dev only) | http://localhost:7007 | click **Enter** as guest |

If the script says a tool is **NOT READY**, that app is not installed yet: run `scripts/status.sh dev`.

### The same thing by hand

If you prefer one terminal per tool, first refresh kubectl, then run each command in its own terminal:

```bash
aws eks update-kubeconfig --name vetcare-dev --region us-east-1 --alias vetcare-dev
kubectl config use-context vetcare-dev
```

| Tool | Command |
|------|---------|
| Argo CD | `kubectl -n argocd port-forward svc/argocd-server 8090:80` |
| Grafana | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80` |
| Prometheus | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9091:9090` |
| Alertmanager | `kubectl -n monitoring port-forward svc/kube-prometheus-stack-alertmanager 9093:9093` |
| OpenCost | `kubectl -n opencost port-forward svc/opencost 9090:9090` |
| Argo Rollouts | `kubectl -n argo-rollouts port-forward svc/argo-rollouts-dashboard 3100:3100` |
| Backstage (dev only) | `kubectl -n backstage port-forward svc/backstage 7007:7007` |

Passwords:

```bash
# Argo CD
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
# Grafana
kubectl -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

### When a port-forward fails

| Error | Meaning | Fix |
|-------|---------|-----|
| `no such host` or `Unable to connect to the server` | the cluster does not exist (deleted by `down.sh`) or kubectl has an old address | `scripts/status.sh dev`; build with `scripts/up.sh dev` if it is gone |
| `x509: certificate signed by unknown authority` | kubectl has the certificate of an older cluster with the same name | `aws eks update-kubeconfig --name vetcare-dev --region us-east-1 --alias vetcare-dev` |
| `Error from server (NotFound): services "..." not found` or `namespaces "..." not found` | Argo CD has not installed that app (yet) | `scripts/status.sh dev` and fix the stuck app with the lowest wave |
| `error: lost connection to pod` | the pod restarted, or the cluster is being deleted | run the command again (`open-tools.sh` reconnects by itself) |
| `address already in use` | another port-forward already uses that port | close the old terminal, or `lsof -i :<port>` to find it |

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

argocd login localhost:8090 --username admin --password <argocd-password> --insecure   # with the port-forward open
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
then runs `terraform destroy`, and finally removes the `vetcare-dev` entry from `~/.kube/config`
(the cluster and its certificate no longer exist). The small state bucket is kept.

After `down.sh`, port-forwards fail with `no such host`. That is expected: build again with `scripts/up.sh dev`.

Check that nothing is left: AWS console > **EC2** (instances, load balancers, volumes), **RDS**, **VPC**, **NAT gateways**.

---

## 13. Run the app on your laptop

```bash
docker compose up --build                       # http://localhost:8080
VETCARE_PORT=18080 docker compose up --build    # if port 8080 is busy
```

Tests (the same command CI runs):

```bash
cd app/vetcare-api
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt pytest httpx
python -m pytest -q tests        # expected: 5 passed
```

`python -m pytest` (not plain `pytest`) adds the app folder to Python's path so the tests can `import main`.

---

## 14. Troubleshooting

| Problem | What to check |
|---------|---------------|
| First step for any problem | `scripts/status.sh dev`. It tells you whether the cluster exists, whether kubectl can reach it, which apps are stuck and which pods are stuck. |
| An Argo CD app stays **OutOfSync**, **Progressing** or **Degraded** | Fix the stuck app with the **lowest wave** first; later waves wait for it. Read its error: `kubectl -n argocd get application <app> -o jsonpath='{.status.operationState.message}'; echo`. Apps retry by themselves; in the Argo CD UI click **Sync** to retry now. |
| Many apps **OutOfSync** with `failed calling webhook "mservice.elbv2.k8s.aws" ... x509: certificate signed by unknown authority` (often seen as `policies` failing with `service "kyverno-svc" not found`, or OpenCost crash-looping because Prometheus has no Service) | The load balancer controller's webhook certificate and its CA got out of step: the chart makes a new self-signed certificate each time Argo CD renders it. `gitops/platform/values.yaml` now tells Argo CD to keep the first one (`ignoreDifferences` on that component). To repair a cluster that already has the bad pair: `kubectl -n kube-system delete secret aws-load-balancer-tls; kubectl delete mutatingwebhookconfiguration,validatingwebhookconfiguration aws-load-balancer-webhook`, then in Argo CD sync `aws-load-balancer-controller` and run `kubectl -n kube-system rollout restart deploy/aws-load-balancer-controller`. The other apps recover by themselves on their next retry. |
| **velero** (and so **platform**) stays **Degraded** with `Caused by velero.io/Backup:...-hourly-...` | An hourly backup ran before wave 3 created the `vetcare`/`sre` namespaces and ended *PartiallyFailed*. Argo CD now ignores backup results for health (`resource.customizations.health.velero.io_Backup` in `infra/terraform/modules/platform/main.tf`; run `scripts/tf.sh dev apply` to load it into a running cluster). On an older cluster: `velero backup delete <name> -n velero --confirm`. |
| Backstage UI (http://localhost:7007) shows `Missing required config value at 'app.title'` | The chart runs Backstage with only the `appConfig` from `gitops/platform/values.yaml` (component `backstage`), not the image's defaults, so required keys like `app.title`, `organization.name`, `app.packages: all` (else `No implementation available for apiRef{plugin.notifications.service}`) and the `page:catalog` path `/` (else a 404 on the home page) must be set there. Merge to `main`; Argo CD rolls the pod. |
| Backstage catalog is empty; logs say `Unable to read url ... 401 Unauthorized` | `platform/backstage-github-token` in Secrets Manager holds a placeholder or expired token. Store a real one (`aws secretsmanager put-secret-value --secret-id platform/backstage-github-token --secret-string '{"token":"github_pat_<real>"}'`), then `kubectl -n backstage annotate externalsecret backstage-github force-sync=$(date +%s) --overwrite` and `kubectl -n backstage rollout restart deploy/backstage`. |
| Prometheus, Loki or Tempo pod **Pending** with an unbound PVC | the gp3 StorageClass is missing: `kubectl get storageclass` must show `gp3 (default)`. It comes from the `nodes-and-storage` app (wave -1). |
| Port-forward errors | see the table at the end of section 8 |
| `vetcare-api` app shows nothing | CI has not written an image yet: `gitops/apps/vetcare-api/values-dev.yaml` still has `digest: ""`. Run step 7 and check the **build** job ran. |
| Pods **Pending** for a long time | `kubectl -n kube-system logs deploy/karpenter`. Usually a Spot capacity or service-quota limit. Ask AWS for a higher "Running On-Demand/Spot" vCPU limit. |
| No load balancer address | `kubectl -n kube-system logs deploy/aws-load-balancer-controller` |
| `ExternalSecret` *-db* or *-gen-* shows **SecretSyncedError** and the logs say `Password.generators.external-secrets.io ... not found` | The password generator must be created before the ExternalSecret that reads it. The golden-path chart does this with sync waves (generator -3, secret -2, database job -1, app 0). If you write your own chart, keep that order. |
| `ExternalSecret` shows **SecretSyncedError** | the secret in step 6 is missing or has a different name or field |
| Kyverno blocks a signed image in staging/prod | `cosign verify <image> --certificate-oidc-issuer https://token.actions.githubusercontent.com --certificate-identity-regexp 'github.com/<you>/vetcare'` should pass. Then `kubectl -n kyverno logs deploy/kyverno-admission-controller`. While debugging, set `kyverno_mode = "Audit"` in the tfvars and run `scripts/tf.sh <env> apply`. |
| A workflow fails at *configure-aws-credentials* with `Not authorized to perform sts:AssumeRoleWithWebIdentity` | The IAM role does not trust the name GitHub puts in its token. Newer repos use GitHub's immutable format (`repo:owner@<id>/name@<id>`). See it with `gh api repos/<you>/vetcare/actions/oidc/customization/sub`. Fix: `scripts/tf.sh global apply` (with `gh` logged in) adds that name to the roles' trust. Also check the GitHub variables `AWS_ECR_ROLE_ARN` / `AWS_TERRAFORM_ROLE_ARN`. |
| AI review step fails | `ANTHROPIC_API_KEY` secret missing |
| `up.sh` says the OIDC provider already exists | set `CREATE_GITHUB_OIDC_PROVIDER=false` in config.env |
| `down.sh` fails on VPC delete | rerun `scripts/down.sh dev`; it sweeps leftover load balancers, security groups and disks |

---

## 15. Versions used

Checked on 20 December 2026. Every version lives in one file, shown in the last column.

| Component | Version | Set in |
|-----------|---------|--------|
| Kubernetes (EKS) | 1.36 | `infra/terraform/live/variables.tf` |
| Karpenter | 1.15.4 | `infra/terraform/live/variables.tf` |
| Argo CD chart | 10.20.12 (Argo CD 3.6) | `infra/terraform/live/variables.tf` |
| argocd-apps chart | 2.0.10 | `infra/terraform/live/variables.tf` |
| AWS Load Balancer Controller chart | 3.8.0 | `gitops/platform/values.yaml` |
| External Secrets chart | 2.15.0 | `gitops/platform/values.yaml` (3.0 exists; it is a major upgrade, test it before you move) |
| Kyverno chart | 3.10.0 (Kyverno 1.20) | `gitops/platform/values.yaml` |
| Argo Rollouts chart | 2.44.1 (Rollouts 1.11) | `gitops/platform/values.yaml` and `gitops/multicluster/aks.yaml` |
| VPA chart (Fairwinds) | 5.2.2 | `gitops/platform/values.yaml` |
| kube-prometheus-stack chart | 96.9.1 | `gitops/platform/values.yaml` |
| Loki chart | 7.7.0 | `gitops/platform/values.yaml` |
| Tempo chart (grafana-community) | 3.2.2 | `gitops/platform/values.yaml` |
| OpenTelemetry Collector chart | 0.185.0 | `gitops/platform/values.yaml` |
| OpenCost chart | 2.5.37 | `gitops/platform/values.yaml` |
| Velero chart | 12.2.6 (Velero 1.18) | `gitops/platform/values.yaml` |
| Chaos Mesh chart | 2.8.10 | `gitops/platform/values.yaml` |
| Backstage chart | 2.13.0 | `gitops/platform/values.yaml` |
| Terraform AWS provider | ~> 6.59 | `infra/terraform/*/main.tf` |
| Terraform AWS modules | eks ~> 21.30, vpc ~> 6.9, eks-pod-identity ~> 2.12 | `infra/terraform/modules/*` |
| Python app | Python 3.14, FastAPI 0.168.3 | `app/*/requirements.txt`, `app/*/Dockerfile` |
| Claude model / SDK | `claude-opus-5-5`, anthropic 2.23.0 | `.github/scripts/ai_review.py`, `app/incident-summarizer/` |

To check for newer chart versions later: `helm search repo <chart> --versions | head` after
`helm repo add <name> <repoURL>` (the repo URL is next to each chart in `gitops/platform/values.yaml`).
