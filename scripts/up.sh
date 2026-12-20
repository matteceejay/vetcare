#!/usr/bin/env bash
# Build one environment from nothing: AWS network, EKS, RDS, IAM, then Argo CD installs the rest.
#
#   scripts/up.sh            # dev
#   scripts/up.sh staging
#   scripts/up.sh prod
set -euo pipefail
source "$(dirname "$0")/lib.sh"

ENV="${1:-dev}"
need terraform aws kubectl helm
load_config
START=$(date +%s)

say "1/4 Account-wide resources (GitHub OIDC roles, budget)"
"$ROOT/scripts/tf.sh" global apply

say "2/4 $ENV: VPC, EKS, RDS, IAM, Karpenter, Argo CD"
"$ROOT/scripts/tf.sh" "$ENV" apply

say "3/4 Connecting kubectl (new cluster = new address and certificate, so this always refreshes them)"
kubeconfig "$ENV"
kubectl config use-context "vetcare-$ENV" >/dev/null

say "4/4 Waiting for Argo CD to install the platform (up to 40 min)"
READY=false
for _ in $(seq 1 80); do
  total=$(kubectl -n argocd get applications --no-headers 2>/dev/null | wc -l | tr -d ' ')
  healthy=$(kubectl -n argocd get applications --no-headers 2>/dev/null | grep -c 'Synced *Healthy' || true)
  echo "   $healthy / $total apps synced and healthy"
  if [[ "$total" -gt 0 && "$healthy" -eq "$total" ]]; then
    READY=true
    break
  fi
  sleep 30
done

MINUTES=$(( ($(date +%s) - START) / 60 ))

if [[ "$READY" != true ]]; then
  "$ROOT/scripts/status.sh" "$ENV" || true
  die "$ENV is not ready after ${MINUTES} minutes, so the time was NOT written to scripts/timings.log. Fix the first app listed above and run scripts/up.sh $ENV again (it is safe to rerun)."
fi

echo "$(date -u +%FT%TZ) up $ENV took ${MINUTES} min" >> "$ROOT/scripts/timings.log"

say "Done: $ENV is ready in ${MINUTES} minutes (saved to scripts/timings.log)"
cat <<EOF

Open every tool (Argo CD, Grafana, Prometheus, Alertmanager, OpenCost, Rollouts, Backstage) with one command:
  scripts/open-tools.sh $ENV

VetCare public URL (after CI has built the first image, see setup guide step 7):
  kubectl -n vetcare get ingress vetcare-api -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'; echo

When you are done, save money with:  scripts/down.sh $ENV
EOF
