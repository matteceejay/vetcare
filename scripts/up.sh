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

say "3/4 Connecting kubectl"
kubeconfig "$ENV"
kubectl config use-context "vetcare-$ENV" >/dev/null

say "4/4 Waiting for Argo CD to install the platform (up to 25 min)"
for _ in $(seq 1 50); do
  total=$(kubectl -n argocd get applications --no-headers 2>/dev/null | wc -l | tr -d ' ')
  healthy=$(kubectl -n argocd get applications --no-headers 2>/dev/null | grep -c 'Synced *Healthy' || true)
  echo "   $healthy / $total apps synced and healthy"
  [[ "$total" -gt 0 && "$healthy" -eq "$total" ]] && break
  sleep 30
done

MINUTES=$(( ($(date +%s) - START) / 60 ))
echo "$(date -u +%FT%TZ) up $ENV took ${MINUTES} min" >> "$ROOT/scripts/timings.log"

say "Done: $ENV is ready in ${MINUTES} minutes (saved to scripts/timings.log)"
cat <<EOF

Argo CD password:
  kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

Open the tools (each in its own terminal), then browse to localhost:
  kubectl -n argocd port-forward svc/argocd-server 8080:80                       # Argo CD   http://localhost:8080 (user admin)
  kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80   # Grafana   http://localhost:3000
  kubectl -n opencost port-forward svc/opencost 9090:9090                        # OpenCost  http://localhost:9090
  kubectl -n argo-rollouts port-forward svc/argo-rollouts-dashboard 3100:3100    # Rollouts  http://localhost:3100
  kubectl -n backstage port-forward svc/backstage 7007:7007                      # Backstage http://localhost:7007 (dev only)

VetCare public URL (after the first image is built by CI):
  kubectl -n vetcare get ingress vetcare-api -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'; echo

When you are done, save money with:  scripts/down.sh $ENV
EOF
