# kubsetup: the VetCare Kubernetes platform

This document is for two groups:

- **Application teams**, who want to run a service. Read parts 1, 2 and 3.
- **The platform team**, who runs the clusters and onboards teams. Read everything, especially parts 4 and 5.

The goal: **a team brings code and a Dockerfile, and the platform does the rest.** Production settings
are the default, not something each team has to remember.

---

## Part 1: What the platform gives every service

When you deploy with the golden path you get all of this without writing it yourself:

| Area | What you get | How |
|------|--------------|-----|
| Deploys | Push to `main` deploys to dev. Staging and prod are a click (promote workflow). | GitHub Actions + Argo CD |
| Safe releases | Canary: 20% then 50% then 100%, with an automatic success-rate check and rollback | Argo Rollouts |
| Scaling | 2 to 20 pods on CPU; new nodes in about a minute | HPA + Karpenter |
| High availability | pods spread across 3 zones; at most 1 pod down during node maintenance | topology spread + PodDisruptionBudget |
| Cost | runs on Spot and Graviton (ARM) nodes; CPU/memory recommendations | Karpenter + VPA |
| Security | signed images only, non-root, read-only filesystem, no Linux capabilities, isolated namespace | Cosign + Kyverno + Pod Security "restricted" + NetworkPolicy |
| Secrets | from AWS Secrets Manager, or random ones generated for you | External Secrets Operator |
| Database | own Postgres database and user on the shared RDS instance | golden-path chart + setup job |
| Monitoring | request metrics, SLO alerts, dashboards, traces, logs | Prometheus, OpenTelemetry, Tempo, Loki, Grafana |
| Backups | your namespace is backed up every hour | Velero |
| Public URL | HTTP on a shared AWS load balancer | AWS Load Balancer Controller |

---

## Part 2: How the cluster is built

```
                       GitHub repo (single source of truth)
                                    |
                   Argo CD (installed by Terraform, then installs everything else)
                                    |
   wave -1   nodes-and-storage   gp3 disk type, Karpenter node pools
   wave  0   controllers         load balancer, External Secrets, Kyverno, Argo Rollouts, VPA, Prometheus + Grafana
   wave  1   add-ons             Loki, Tempo, OpenTelemetry, OpenCost, Velero, Chaos Mesh, Kyverno policies
   wave  2   cluster-config      secret store, alerts, dashboards, chaos schedule
   wave  3   tenants, backstage  one namespace per team + guardrails, developer portal
   wave  4   team-apps           ApplicationSet: one app per gitops/apps/<name>/ folder
```

A wave starts only when every app in the wave before it is Healthy. So an app may only depend on
apps in an earlier wave. Example: Prometheus (wave 0) needs a gp3 disk, so the gp3 StorageClass lives
in wave -1. If you add a component, put it in the first wave where everything it needs already exists.
`scripts/status.sh dev` shows each app's wave and health.

### Nodes

| Pool | Created by | Used for |
|------|-----------|----------|
| `system` (2 to 3 x t3.large, on-demand) | Terraform (EKS managed node group) | Karpenter, Argo CD, CoreDNS |
| `general` (x86, Spot + on-demand) | Karpenter (`gitops/nodes-and-storage`) | platform tools, images that are not multi-arch |
| `graviton` (ARM, Spot + on-demand) | Karpenter | **team apps by default** (cheaper) |

### Namespaces

| Namespace | What runs there |
|-----------|-----------------|
| `argocd` | Argo CD |
| `kube-system` | Karpenter, AWS Load Balancer Controller, CoreDNS, EBS CSI driver, metrics-server |
| `monitoring` | Prometheus, Alertmanager, Grafana |
| `observability` | OpenTelemetry Collector, Loki, Tempo |
| `kyverno`, `external-secrets`, `argo-rollouts`, `vpa`, `opencost`, `velero`, `chaos-mesh`, `backstage` | the tool of the same name |
| `vetcare`, `sre`, ... | **one per team** (from `gitops/tenants/teams/*.yaml`) |

---

## Part 3: Running your application (for app teams)

### Option A: Backstage (easiest)

1. Open Backstage > **Create** > *New service (Python, golden path)*.
2. Fill in the name, team and options (database, public URL, generated secrets).
3. Backstage opens a pull request. Get it reviewed and merge it.
4. Done. CI builds and signs the image, and Argo CD deploys it to dev.

### Option B: By hand (three things)

**1. Your code in `app/<your-service>/`**, with a `Dockerfile`. Your container must:

| Rule | Why |
|------|-----|
| Listen on one port (default 8080) | the Service and load balancer use it |
| Serve `GET /healthz` (alive) and `GET /readyz` (ready for traffic) | probes; you can change the paths |
| Serve `GET /metrics` in Prometheus format with `http_requests_total{status=...}` and `http_request_duration_seconds` | canary analysis and SLOs use these |
| Run as a non-root user (for example `USER 10001`) | Pod Security "restricted" |
| Write only to `/tmp` | the root filesystem is read-only |
| Build for amd64 and arm64 | CI does this for you |

No metrics yet? Set `metrics.enabled: false`. The canary check then treats the release as healthy.

**2. A folder `gitops/apps/<your-service>/`** with:

`app.yaml`: who owns it.
```yaml
name: pet-reminders
team: vetcare          # your namespace
```

`values.yaml`: settings for all environments (only what differs from the defaults).
```yaml
port: 8080
ingress:
  enabled: true        # public URL
  path: /reminders
database:
  enabled: true        # gives you DB_HOST, DB_NAME, DB_USER, DB_PASSWORD
env:
  LOG_LEVEL: info
secrets:
  generated: [SESSION_SECRET]
  fromAws:
    SMS_API_KEY: { key: teams/vetcare/sms, property: api_key }
```

`values-dev.yaml`, `values-staging.yaml`, `values-prod.yaml`: per-environment overrides. Start them as:
```yaml
image:
  repository: ""
  digest: ""
```
CI fills in `image` for dev. The promote workflow fills in staging and prod.

**3. Merge to `main`.** That is all. The ApplicationSet finds your folder and deploys it into your namespace.

### All settings

Full list with comments: `gitops/charts/service/values.yaml`.

| Setting | Default | Notes |
|---------|---------|-------|
| `port` | 8080 | container port |
| `env` | `{}` | plain environment variables |
| `resources.requests` | 100m CPU, 128Mi | use the VPA recommendation to tune |
| `resources.limits.memory` | 256Mi | required |
| `probes.liveness` / `probes.readiness` | `/healthz` / `/readyz` | |
| `autoscaling.minReplicas` / `maxReplicas` / `cpuPercent` | 2 / 20 / 70 | |
| `canary.steps` | 20%, 2m, 50%, 2m | Argo Rollouts steps |
| `canary.successRate` | 0.95 | roll back below this |
| `ingress.enabled` / `ingress.path` | false / `/` | shared ALB |
| `database.enabled` | false | Postgres on the shared RDS |
| `secrets.fromAws` | `{}` | must be under `teams/<namespace>/` |
| `secrets.generated` | `[]` | random 32-character values, created once |
| `graviton` | true | set false if your image is x86 only |
| `spot` | true | set false for work that must not be interrupted |
| `metrics.enabled` / `tracing.enabled` / `vpa.enabled` | true | |

### Day-to-day tasks

| I want to... | Do this |
|--------------|---------|
| Deploy a new version | merge to `main` (dev). Then Actions > promote (dev to staging to prod). |
| See my app | Argo CD UI, or `kubectl -n <team> get rollout,pods` |
| Watch a release | `kubectl argo rollouts get rollout <app> -n <team> -w` or the Rollouts dashboard |
| Roll back | `git revert` the commit and push. Emergency: `kubectl argo rollouts abort <app> -n <team>` |
| See logs | Grafana > Explore > Loki: `{k8s_namespace_name="<team>"}`, or `kubectl -n <team> logs -l app.kubernetes.io/name=<app>` |
| See traces | Grafana > Explore > Tempo, service name = your app name |
| Add a secret | `aws secretsmanager create-secret --name teams/<team>/<name> --secret-string '{"key":"value"}'`, then add it under `secrets.fromAws` |
| Right-size | `kubectl -n <team> describe vpa <app>` and copy the "Target" values into `resources.requests` |
| Check my cost | OpenCost UI or Grafana *DORA and FinOps* |
| Debug a pod | `kubectl -n <team> describe pod <pod>` / `kubectl -n <team> exec -it <pod> -- sh` |

Changes made by hand with kubectl are put back by Argo CD within minutes. Always change Git.

### Getting access to your namespace

Your team has an IAM role `vetcare-<env>-team-<team>`. Ask the platform team to allow you to assume it, then:

```bash
aws eks update-kubeconfig --name vetcare-dev --role-arn arn:aws:iam::<account>:role/vetcare-dev-team-<team> --alias <team>-dev
kubectl --context <team>-dev -n <team> get pods
```

---

## Part 4: Onboarding a team (for the platform team)

Add one file, or use the Backstage *New team* template:

`gitops/tenants/teams/pet-insurance.yaml`
```yaml
name: pet-insurance
description: Pet insurance quotes
budgetUSD: 100
quota:
  cpu: "10"
  memory: 20Gi
  pods: "50"
```

Merge it. Two pipelines pick it up:

| Pipeline | Creates |
|----------|---------|
| Argo CD (`tenants` app) | Namespace with Pod Security "restricted", ResourceQuota, LimitRange, default-deny NetworkPolicy, RoleBinding (group `team-pet-insurance` gets `edit` in this namespace only), Argo CD AppProject (can only deploy here), budget alert |
| Terraform (`terraform` workflow) | IAM role `vetcare-<env>-team-pet-insurance` and an EKS access entry that maps it to the Kubernetes group `team-pet-insurance` |

Then add the team name to the `team` list in `backstage/templates/new-service/template.yaml` so it shows in the form.

---

## Part 5: Security. How teams are kept in their own namespace

### The layers

A person on team **vetcare** goes through these checks:

```
IAM role vetcare-dev-team-vetcare
   -> EKS access entry: no AWS cluster policy, only the Kubernetes group "team-vetcare"
      -> RBAC RoleBinding in namespace "vetcare": group team-vetcare = ClusterRole "edit"
         (no binding anywhere else = no access anywhere else; "edit" cannot change RBAC)
         -> Pod Security "restricted": no root, no privileged, no host access
            -> Kyverno: only signed, scanned images, with resource limits
               -> ResourceQuota / LimitRange: cannot take the whole cluster
                  -> NetworkPolicy: other teams' pods cannot connect in
```

And on the GitOps side:

- The team's Argo CD **AppProject** only allows its own namespace, no cluster-wide objects, and no
  changes to its quota, limits, network policy or RBAC.
- The golden-path chart refuses secrets outside `teams/<namespace>/`, and the External Secrets IAM
  role can only read `teams/*`, `platform/*` and RDS-managed secrets.

### Demonstrate it

**Step 1: run the automatic demo**

```bash
scripts/tenant-demo.sh dev vetcare
```

It logs in as the vetcare team's IAM role and runs each check. Expected results:

| Command | Expected |
|---------|----------|
| `kubectl auth whoami` | groups include `team-vetcare` |
| `kubectl -n vetcare get pods` | works |
| `kubectl -n vetcare auth can-i create deployments` | `yes` |
| `kubectl -n sre get pods` | `Forbidden` |
| `kubectl -n sre get secrets` | `Forbidden` |
| `kubectl get nodes` | `Forbidden` |
| `kubectl create namespace hacker-space` | `Forbidden` |
| `kubectl -n vetcare delete resourcequota team-quota` | `Forbidden` (edit cannot touch quotas) |
| `kubectl -n vetcare auth can-i create rolebindings` | `no` |
| privileged pod in `vetcare` | refused by Pod Security ("violates PodSecurity restricted") |

**Step 2: show the network isolation**

As an admin, start a test pod in the `sre` namespace and try to reach VetCare in another namespace:

```bash
kubectl -n sre run nettest --rm -it --restart=Never --image=curlimages/curl:8.17.0 \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":100,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"nettest","image":"curlimages/curl:8.17.0","command":["curl","-m","5","-s","http://vetcare-api.vetcare/healthz"],"resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"memory":"32Mi"}},"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}'
```

Expected: it times out (exit code 28). Run the same in the `vetcare` namespace and it answers `{"ok":true}`.

**Step 3: show the GitOps guardrail**

Add this to a team app's `values.yaml`, then run `helm template` (or push it):
```yaml
secrets:
  fromAws:
    STOLEN: { key: teams/sre/anthropic-api-key, property: api_key }
```
```bash
helm template x gitops/charts/service -n vetcare -f gitops/apps/vetcare-api/values.yaml \
  --set image.repository=x --set image.digest=y --set secrets.fromAws.STOLEN.key=teams/sre/anthropic-api-key \
  --set secrets.fromAws.STOLEN.property=api_key
# Error: secret teams/sre/anthropic-api-key must live under teams/vetcare/
```

**Step 4: show the policy reports**

```bash
kubectl get policyreports -A                               # Kyverno results per namespace
kubectl get ns vetcare --show-labels                       # pod-security.kubernetes.io/enforce=restricted
kubectl -n vetcare get resourcequota,limitrange,networkpolicy,rolebinding
```

### Known limits (say these honestly)

- All teams share one RDS instance. Each service gets its own database and user, but the setup job uses the
  admin login. For strict isolation give sensitive teams their own RDS instance, or use IAM database auth.
- The team IAM roles trust the whole AWS account (fine for a demo). In a company, trust your SSO group instead.
- Network policies only limit incoming traffic. Add egress rules if teams must not call each other's services directly.
