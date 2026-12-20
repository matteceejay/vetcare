#!/usr/bin/env bash
# Opens every platform tool on localhost with ONE command. Keep this terminal open; Ctrl-C closes them all.
#
#   scripts/open-tools.sh        # dev
#   scripts/open-tools.sh prod
#
# What it does:
#   1. Refreshes ~/.kube/config for the cluster. Every rebuild gives the cluster a new address and a new
#      certificate, so an old kubeconfig fails with "no such host" or "x509: certificate signed by unknown authority".
#   2. Checks each tool's Kubernetes Service exists. If not, it tells you which Argo CD app to look at.
#   3. Starts "kubectl port-forward" for each tool and restarts it if the connection drops
#      (for example "lost connection to pod" when a pod restarts).
set -uo pipefail
source "$(dirname "$0")/lib.sh"
ENV="${1:-dev}"
load_config
CLUSTER="$(cluster_name "$ENV")"
K="kubectl --context vetcare-$ENV"
LOGS="${TMPDIR:-/tmp}/vetcare-port-forward"
mkdir -p "$LOGS"

STATUS=$(aws eks describe-cluster --name "$CLUSTER" --query cluster.status --output text 2>/dev/null)
[[ -n "$STATUS" ]] || die "Cluster $CLUSTER does not exist. Build it with: scripts/up.sh $ENV"
[[ "$STATUS" == "ACTIVE" ]] || die "Cluster $CLUSTER is $STATUS, not ACTIVE yet. Wait for scripts/up.sh to finish, then run this again."
say "Refreshing kubectl address and certificate for $CLUSTER"
kubeconfig "$ENV"
$K get --raw /readyz >/dev/null 2>&1 || die "kubectl cannot reach $CLUSTER. Check: aws sts get-caller-identity"

# Stop all port-forwards when this script stops (Ctrl-C or closing the terminal)
trap 'trap - INT TERM EXIT; echo; echo "Closing all port-forwards"; kill 0' INT TERM EXIT

# forward <name> <namespace> <service> <local port> <service port> <argo cd app>
forward() {
  local name="$1" ns="$2" svc="$3" lport="$4" sport="$5" app="$6"
  if ! $K -n "$ns" get service "$svc" >/dev/null 2>&1; then
    printf "  %-13s NOT READY  service %s/%s does not exist yet. Check: kubectl -n argocd get application %s\n" "$name" "$ns" "$svc" "$app"
    return
  fi
  if lsof -nP -iTCP:"$lport" -sTCP:LISTEN >/dev/null 2>&1; then
    printf "  %-13s SKIPPED    port %s is already used on this laptop (another port-forward still running?)\n" "$name" "$lport"
    return
  fi
  (
    while true; do
      $K -n "$ns" port-forward "service/$svc" "$lport:$sport" >>"$LOGS/$name.log" 2>&1
      sleep 2   # connection dropped (pod restarted?): reconnect
    done
  ) &
  printf "  %-13s http://localhost:%s\n" "$name" "$lport"
}

say "Starting port-forwards (logs in $LOGS)"
forward "Argo CD"      argocd        argocd-server                     8090 80   "(installed by Terraform)"
forward "Grafana"      monitoring    kube-prometheus-stack-grafana     3000 80   kube-prometheus-stack
forward "Prometheus"   monitoring    kube-prometheus-stack-prometheus  9091 9090 kube-prometheus-stack
forward "Alertmanager" monitoring    kube-prometheus-stack-alertmanager 9093 9093 kube-prometheus-stack
forward "OpenCost"     opencost      opencost                          9090 9090 opencost
forward "Rollouts"     argo-rollouts argo-rollouts-dashboard           3100 3100 argo-rollouts
if [[ "$ENV" == "dev" ]]; then
  forward "Backstage"  backstage     backstage                         7007 7007 backstage
fi

say "Logins"
ARGO_PW=$($K -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' 2>/dev/null | base64 -d)
GRAFANA_PW=$($K -n monitoring get secret kube-prometheus-stack-grafana -o jsonpath='{.data.admin-password}' 2>/dev/null | base64 -d)
echo "  Argo CD    user admin   password ${ARGO_PW:-(not found)}"
echo "  Grafana    user admin   password ${GRAFANA_PW:-(not found)}"
echo "  Backstage  click 'Enter' as guest"
echo "  The others need no login."
echo
echo "Keep this terminal open. Press Ctrl-C to close every port-forward."
wait
