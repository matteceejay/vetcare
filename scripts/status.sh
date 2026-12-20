#!/usr/bin/env bash
# Health check of one environment. Run it whenever something does not open or does not work.
#
#   scripts/status.sh          # dev
#   scripts/status.sh prod
#
# It answers, in order:
#   1. Does the EKS cluster exist in AWS?
#   2. Can kubectl reach it? (refreshes the address and certificate in ~/.kube/config)
#   3. Which Argo CD apps are not Synced + Healthy, and why?
#   4. Which pods are stuck?
set -uo pipefail
source "$(dirname "$0")/lib.sh"
ENV="${1:-dev}"
load_config
CLUSTER="$(cluster_name "$ENV")"
K="kubectl --context vetcare-$ENV"

say "1. Cluster $CLUSTER in AWS"
STATUS=$(aws eks describe-cluster --name "$CLUSTER" --query cluster.status --output text 2>/dev/null)
if [[ -z "$STATUS" ]]; then
  echo "   The cluster does not exist. It was never built, or scripts/down.sh $ENV deleted it."
  echo "   Build it with: scripts/up.sh $ENV"
  exit 1
fi
echo "   status: $STATUS"
if [[ "$STATUS" != "ACTIVE" ]]; then
  case "$STATUS" in
    CREATING) echo "   The cluster is still being built (about 10 to 15 minutes). kubectl works once it is ACTIVE." ;;
    DELETING) echo "   The cluster is being deleted (scripts/down.sh). Build it again with: scripts/up.sh $ENV" ;;
    UPDATING) echo "   The cluster is being upgraded. kubectl works once it is ACTIVE again." ;;
    *)        echo "   Something is wrong with the cluster. Look at: AWS console > EKS > $CLUSTER" ;;
  esac
  echo "   Run this script again in a few minutes."
  exit 1
fi

say "2. kubectl connection"
kubeconfig "$ENV"
if ! $K get --raw /readyz >/dev/null 2>&1; then
  echo "   kubectl cannot reach the cluster. Check your AWS login: aws sts get-caller-identity"
  exit 1
fi
echo "   OK: context vetcare-$ENV points to the current cluster (address and certificate refreshed)"
$K get nodes -L karpenter.sh/capacity-type,kubernetes.io/arch --no-headers | awk '{print "   node", $1, $2, $6, $7}'

say "3. Argo CD apps that are not Synced + Healthy"
NOT_OK=$($K -n argocd get applications --no-headers 2>/dev/null | grep -v 'Synced *Healthy')
if [[ -z "$NOT_OK" ]]; then
  echo "   none, every app is Synced + Healthy"
else
  $K -n argocd get applications \
    -o custom-columns='WAVE:.metadata.annotations.argocd\.argoproj\.io/sync-wave,APP:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status' \
    | grep -v 'Synced *Healthy'
  echo
  echo "   Apps install in waves (-1, 0, 1, 2, 3, 4). A wave waits for the one before it,"
  echo "   so fix the app with the LOWEST wave number first. Its details:"
  echo "     kubectl -n argocd get application <app> -o jsonpath='{.status.conditions}'; echo"
  echo "     kubectl -n argocd get application <app> -o jsonpath='{.status.operationState.message}'; echo"
fi

say "4. Pods that are not Running or Completed"
STUCK=$($K get pods -A --no-headers 2>/dev/null | grep -vE 'Running|Completed')
if [[ -z "$STUCK" ]]; then
  echo "   none"
else
  echo "$STUCK"
  echo
  echo "   Pending  -> no node: kubectl -n kube-system logs deploy/karpenter --tail=30"
  echo "   Pending  -> no disk: kubectl get pvc -A   (needs StorageClass gp3: kubectl get storageclass)"
  echo "   Error / CrashLoopBackOff -> kubectl -n <namespace> logs <pod> --previous"
fi
