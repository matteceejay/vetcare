# Document 2: Demo guide

How to use this project to show each experience to a recruiter or hiring manager, and what evidence to collect.

**Before you start:** dev is running (`scripts/up.sh dev`), VetCare has been deployed once by CI, and the
tools from the setup guide (section 8) are open.

---

## How to use this guide

For each experience you get:

- **Show:** the live steps (5 to 10 minutes each).
- **Collect:** screenshots, numbers and links to save in a folder (or a short screen recording).
- **Say:** the key message in one or two sentences.

### A note on honesty

Your CV bullets mention numbers from real work (for example "35% cheaper", "MTTR down 30%",
"45 minutes to under 10"). This project shows **how** you got those results. In a demo, say clearly
which numbers you measured in this project and which came from your job.
Interviewers trust "here is the mechanism, and here is what I measured today" much more than copied numbers.
Every number below comes from a script or a dashboard, so you can measure your own.

### Evidence folder

Create one folder and save everything there:

```
evidence/
  01-foundation/    02-idp/    03-gitops/    04-supply-chain/
  05-finops/        06-observability/    07-ai/    08-resilience/    00-spike/
```

`scripts/spike-demo.sh` and `scripts/dr-drill.sh` also write CSV/log files to `demo/evidence/`.

---

## 0. The headline demo: vaccination spike

The story: VetCare announces a rabies vaccination drive. Thousands of owners book at the same time.

**Show**

1. Open Grafana > *VetCare - Vaccination spike*. Set the time range to "Last 30 minutes".
2. In a terminal: `kubectl get nodes -L karpenter.sh/capacity-type,kubernetes.io/arch -w`
3. Start the spike: `scripts/spike-demo.sh dev` (peak 400 users; use `PEAK=800` for a bigger spike).
4. Talk through what happens:
   - requests per second jump and CPU goes up,
   - the HPA raises the number of pods (it can double every 30 seconds),
   - new pods are *Pending*, so Karpenter starts new **Spot Graviton** nodes in under a minute,
   - latency p95 and error rate stay low,
   - after the spike, pods scale down after 5 minutes and Karpenter removes empty nodes.

**Collect**

- `demo/evidence/spike-*.csv`: pods and nodes over time. Make a small chart from it.
- `demo/evidence/spike-*-k6.json`: total requests, error rate, p95 latency.
- Grafana screenshot of the whole dashboard during the peak.
- Numbers for your story: max pods, max nodes, time from spike to new node Ready, error rate, p95.

**Say**: "Demand went up 20 times in one minute. Pods scaled with HPA, nodes with Karpenter on Spot
Graviton, and users saw p95 under 500 ms with under 1% errors. When the spike ended, it scaled back by itself, so we only paid for the peak while it lasted."

---

## 1. Platform foundation (Terraform, remote state, OIDC)

**Show**

1. The module layout: `infra/terraform/modules/` (vpc, eks, rds, addons-iam, backup, platform) and how
   `live/main.tf` wires them. One root, three `envs/*.tfvars` files, one state file per environment.
2. Remote state: S3 console > `vetcare-tfstate-...` > `live/dev/terraform.tfstate` (versioned, locked with S3 native locking).
3. OIDC: GitHub > Settings > Secrets shows **no AWS keys**. IAM console > role `vetcare-github-terraform` > Trust relationships shows the GitHub OIDC condition for your repo only.
4. Build time: `cat scripts/timings.log`, or the Terraform workflow summary ("Took N minutes").
5. Open a PR that changes a tfvars value and show the plan and AI review on the PR.

**Collect**

- `scripts/timings.log` lines for dev, staging and prod (aim: each one under an hour).
- Screenshot of a green `terraform` workflow run with its duration.
- Screenshot of the IAM trust policy (OIDC) and the empty AWS-secrets list in GitHub.
- `terraform state list | wc -l` to show how many resources one command builds.

**Say**: "A new environment is one tfvars file and one command or pipeline run. It took N minutes here,
with no long-lived cloud keys anywhere."

---

## 2. Internal developer platform (Backstage golden paths)

**Show**

1. Backstage (http://localhost:7007) > Catalog: VetCare system, components, teams.
2. **Create** > *New service (Python, golden path)*. Fill in the name `pet-reminders`, team `vetcare`, and tick database and a generated secret `SESSION_SECRET`. **Start a stopwatch.**
3. Backstage opens a PR. Show the files: app code, Dockerfile, tests, and 4 small values files. That is all a team writes.
4. Merge the PR. CI builds, scans, signs and commits the digest. Argo CD deploys.
5. `kubectl -n vetcare get rollout,pods,externalsecret,job` shows the database user, secrets, HPA and metrics, all made automatically. **Stop the stopwatch** when the pod is Ready.
6. Optional: *New team* template creates a namespace, quota, network isolation, IAM role and a budget alert from one form.

**Collect**

- Stopwatch time from "Create" to "pod Ready" (typically 10 to 20 minutes, mostly CI build time).
- Screenshots: template form, the PR, the running app in Argo CD.
- The size of the PR: lines a team wrote vs what the platform added.

**Say**: "A team gets a production-ready service (CI/CD, signing, canary, autoscaling, monitoring, database,
secrets) from one form, in under 30 minutes, without a ticket."

---

## 3. GitOps (Argo CD, drift, canary with auto rollback, multi-cloud)

**Show drift detection and repair**

```bash
kubectl -n vetcare delete service vetcare-api            # someone breaks something by hand
kubectl -n vetcare get service vetcare-api -w            # back in a few seconds
kubectl -n vetcare patch pdb vetcare-api --type merge -p '{"spec":{"maxUnavailable":10}}'   # weaken a guardrail
kubectl -n vetcare get pdb vetcare-api -o jsonpath='{.spec.maxUnavailable}'; echo        # back to 1 shortly
```

In the Argo CD UI, *History and Rollback* shows the self-heal.

**Show a canary that rolls back by itself**

1. Start light traffic: `PEAK=60 scripts/spike-demo.sh dev` (in another terminal).
2. Ship a "bad release": in `gitops/apps/vetcare-api/values-dev.yaml` add

   ```yaml
   env:
     FAILURE_RATE: "0.3"
   ```

   then commit and push.
3. Open the Argo Rollouts dashboard (http://localhost:3100). The canary gets 20% of the pods, the
   analysis checks the canary's success rate in Prometheus every minute, fails, and **aborts**. Traffic goes back to the stable version.
4. Revert the commit (`git revert HEAD && git push`). The next release goes through all steps.

**Show multi-cloud (optional)**: after section 11 of the setup guide, the Argo CD UI shows the same
VetCare app on EKS and on AKS, both synced from the same Git folder.

**Collect**

- Screenshot of the aborted rollout and the failed AnalysisRun (`kubectl -n vetcare get analysisrun`).
- Grafana *DORA and FinOps* > "Change failure rate (7d)" after a few good and one bad release.
- Argo CD screenshot with both clusters (if you did AKS).

**Say**: "Git is the only way to change production. Manual changes are reverted. A bad release reaches
only part of the pods and is rolled back automatically within about 2 minutes, so most bad changes never become incidents."

---

## 4. Supply chain security

**Show**

1. A green `app-ci` run: steps *SBOM (CycloneDX)*, *Vulnerability scan*, *Sign image*, *SLSA build provenance*.
   Download the `supply-chain-vetcare-api` artifact (the SBOM and the scan).
2. Verify from your laptop:

   ```bash
   IMG=$(yq '.image.repository + "@" + .image.digest' gitops/apps/vetcare-api/values-dev.yaml)
   aws ecr get-login-password | docker login --username AWS --password-stdin ${IMG%%/*}
   cosign verify $IMG --certificate-oidc-issuer https://token.actions.githubusercontent.com \
     --certificate-identity-regexp "github.com/<you>/vetcare" | head -c 400
   cosign verify-attestation $IMG --type vuln --certificate-oidc-issuer https://token.actions.githubusercontent.com \
     --certificate-identity-regexp "github.com/<you>/vetcare" > /dev/null && echo "scan attestation OK"
   gh attestation verify oci://$IMG --repo <you>/vetcare
   ```

3. **Block an unsigned image.** Build and push an image by hand (no pipeline, so no signature):

   ```bash
   ACC=$(aws sts get-caller-identity --query Account --output text)
   REG=$ACC.dkr.ecr.us-east-1.amazonaws.com
   docker build -t $REG/vetcare/vetcare-api:unsigned app/vetcare-api && docker push $REG/vetcare/vetcare-api:unsigned
   sed "s/ACCOUNT_ID/$ACC/" demo/policy-test/unsigned-pod.yaml | kubectl --context vetcare-staging apply -f -
   ```

   In staging/prod (Enforce) Kyverno refuses the pod with "Image is not signed by the VetCare CI pipeline".
   In dev (Audit) the pod runs but shows in `kubectl get policyreports -A`.
   To block in dev for the demo: set `kyverno_mode = "Enforce"` in `envs/dev.tfvars` and run `scripts/tf.sh dev apply`.
4. **Block a vulnerable build.** Open a PR that changes the app's base image to an old one
   (for example `FROM python:3.8-slim-buster`). After merge, the build fails at the Trivy step, so the image is never deployed.

**Collect**

- Screenshot of the pipeline steps and the SBOM file.
- Terminal output of `cosign verify` and `gh attestation verify`.
- The Kyverno refusal message.
- The failed Trivy step on the vulnerable base image.

**Say**: "Every image has an SBOM, a vulnerability scan, a keyless signature and SLSA provenance. The
cluster itself refuses anything that did not come from our pipeline or has critical CVEs."

---

## 5. FinOps (Karpenter Spot + Graviton, VPA, OpenCost, budgets)

**Show**

1. Nodes and prices:

   ```bash
   kubectl get nodes -L karpenter.sh/capacity-type,kubernetes.io/arch,node.kubernetes.io/instance-type
   ```

   The system group is 2 on-demand x86 nodes. Everything else is Karpenter, mostly Spot and arm64 (Graviton).
2. OpenCost UI (http://localhost:9090): cost per namespace and per team.
3. Grafana *DORA and FinOps*: monthly cost per namespace, node cost by Spot vs on-demand.
4. Right-sizing: `kubectl -n vetcare describe vpa vetcare-api` shows the recommended CPU and memory next to what we request.
5. Budget alert: set `budgetUSD: 1` in `gitops/tenants/teams/vetcare.yaml`, push, and after about an hour
   `NamespaceOverBudget` fires in Alertmanager. Put it back afterwards.
6. Consolidation: after the spike, show Karpenter removing nodes:
   `kubectl -n kube-system logs deploy/karpenter | grep -i disrupt`.

**How to calculate your saving percentage (be precise)**

1. During the spike, write down each node Karpenter started (instance type and capacity type).
2. Look up the hourly price of each (Spot price from the EC2 console > Spot Requests > Pricing history, on-demand from the AWS pricing page).
3. Compare with the old way: a fixed on-demand x86 group (for example m6i.large) big enough for the peak, running all the time.
4. Saving = 1 - (Karpenter cost / static group cost). Do the same for the VPA recommendation (requested CPU vs recommended CPU).

**Collect**

- The node list with types, and your price table (a small spreadsheet).
- OpenCost and Grafana screenshots.
- VPA recommendation output.
- The budget alert in Alertmanager.

**Say**: "Workloads run on Spot Graviton by default. Karpenter packs and removes nodes, VPA tells teams
what they really need, and every team sees its own cost and gets an alert before it overspends."

---

## 6. Observability and SRE (OpenTelemetry, SLOs, DORA)

**Show**

1. **Traces:** Grafana > Explore > Tempo > Search, service `vetcare-api`. Open a `POST /api/appointments`
   trace: the HTTP span and the Postgres INSERT span.
2. **Logs to traces:** Explore > Loki, query `{k8s_namespace_name="vetcare"}`. Click a log line's `TraceID` to jump to the trace.
3. **Metrics + SLOs:** dashboard *SLOs and error budget*: availability (target 99.5%), latency under 500 ms (target 99%), burn rates.
4. **Burn-rate alert, live:** run light traffic (`PEAK=60 scripts/spike-demo.sh dev`), then
   `kubectl apply -f demo/chaos-latency.yaml` (adds 600 ms delay). Within about 5 minutes `LatencyBudgetFastBurn` fires
   (Alertmanager, http://localhost:9093). Write down the time the chaos started and the time the alert fired.
5. Stop it: `kubectl delete -f demo/chaos-latency.yaml`. Write down when the alert resolved.
6. **DORA:** Grafana *DORA and FinOps* (deploys, rollbacks, change failure rate) and `scripts/dora.sh 30` (deployment frequency, lead time, MTTR).
7. Datadog (optional): set `enable_datadog = true` in the tfvars, add the secret, and the same traces and logs also go to Datadog.

**Collect**

- Screenshots: a trace, a log line linked to its trace, the SLO dashboard during the chaos.
- Time to detect (chaos start to alert) and time to recover (fix to alert resolved).
- Output of `scripts/dora.sh 30`.

**MTTR before and after (how to measure)**: run the latency drill twice. First, only look at raw
dashboards and logs to find the cause, and time yourself. Then use the SLO alert, the AI incident draft
(section 7) and the trace-to-log links, and time yourself again. The difference is your measured MTTR improvement.

**Say**: "One OpenTelemetry pipeline sends traces and logs, Prometheus has the metrics, and Grafana links
them. Alerts are based on the error budget, so we page when users are hurt, not on noise."

---

## 7. AI in delivery

**Show**

1. **AI code review:** open a PR with a small, deliberate bug, for example in `app/vetcare-api/main.py`
   remove the `if appt.service_id not in SERVICE_IDS` check. The `ai-review` workflow comments on the PR within a minute or two.
2. **AI Terraform review:** open a PR that makes something risky, for example set `block_public_acls = false`
   in `modules/backup/main.tf`. The Terraform workflow posts the plan and a review that flags the risk.
3. **AI incident draft:** during the latency chaos from section 6, the critical alert goes to
   `incident-summarizer`. It reads recent error logs from Loki, asks Claude for a draft, and opens a GitHub
   issue labelled `incident` with summary, impact, likely cause and next steps.
   Logs: `kubectl -n sre logs deploy/incident-summarizer` (or `kubectl -n sre logs -l app.kubernetes.io/name=incident-summarizer`).

**Collect**

- Screenshots of the PR comments (code and Terraform).
- PR timeline: PR opened vs AI comment posted (review turnaround in minutes).
- The incident issue, plus the time from alert firing to issue created.
- An honest note: AI is a first pass, and a human still approves every PR and owns every incident.

**Say**: "Reviewers get a first pass in about two minutes, including a plain-English read of the
Terraform plan. On-call gets a draft incident report before they open their laptop."

---

## 8. Resilience (Velero, cross-region backups, chaos, failover drills)

**Show**

1. Backups exist: `velero backup get` (hourly team backups, daily full backups).
2. **Namespace disaster drill (timed):** `scripts/dr-drill.sh namespace dev`. It backs up, deletes
   the whole `vetcare` namespace, restores it with Velero and waits until the app is healthy.
   The time goes to `demo/evidence/dr-drills.log`.
3. **Database region drill (timed):** `scripts/dr-drill.sh rds dev` restores the database in the DR
   region from the replicated backups. Clean up with `scripts/dr-drill.sh rds-cleanup dev`.
4. **Scheduled chaos:** `kubectl -n chaos-mesh get schedule` shows a pod being killed every 30 minutes.
   Run the spike or light load during one: the error rate stays near zero.
5. **Failover drill:** `kubectl apply -f demo/chaos-node-loss.yaml` kills half of the pods at once.
   Watch them come back and the SLO stay green.

**Collect**

- `demo/evidence/dr-drills.log` (recovery times).
- `velero backup get` and `velero restore get` output.
- AWS console screenshot of RDS > Automated backups > Replicated in the DR region.
- Grafana error-rate panel during the chaos (flat line = success).

**Before vs after**: time a manual recovery once (delete the namespace, then rebuild it by hand from
notes), then the scripted drill. That gives you your own "X minutes to Y minutes" number.

**Say**: "We practise failure on a schedule. Restoring a lost namespace is one command and takes N
minutes. The database can be restored in another region from replicated backups."

---

## Suggested 15-minute live demo

| Minute | What |
|--------|------|
| 0-2 | Architecture: README table + Argo CD tree view |
| 2-6 | Vaccination spike: Grafana + nodes scaling (section 0) |
| 6-8 | Bad release rolls back by itself (section 3) |
| 8-10 | Unsigned image blocked + cosign verify (section 4) |
| 10-12 | Backstage: new service form and PR (section 2) |
| 12-14 | Trace to logs, SLO alert, AI incident issue (sections 6 and 7) |
| 14-15 | Cost per team and Spot/Graviton nodes (section 5) |

Start the spike and the latency chaos a few minutes early so the graphs have data.

## Evidence checklist

- [ ] `scripts/timings.log` for each environment
- [ ] Spike CSV + k6 summary + Grafana screenshot
- [ ] Backstage template to pod-ready time
- [ ] Aborted canary screenshot and change failure rate
- [ ] cosign / gh attestation verify output and Kyverno refusal
- [ ] Node list with Spot/Graviton, price table, OpenCost screenshot, VPA output
- [ ] Trace, logs-to-trace, SLO dashboard, alert detect/resolve times, `dora.sh` output
- [ ] AI PR comment, AI Terraform review, AI incident issue
- [ ] `dr-drills.log` and backup list
- [ ] Run `scripts/down.sh dev` when finished
