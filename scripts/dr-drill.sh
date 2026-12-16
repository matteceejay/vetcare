#!/usr/bin/env bash
# Disaster recovery drills. Each one is timed and written to demo/evidence/dr-drills.log
#
#   scripts/dr-drill.sh namespace [env]   # lose the vetcare namespace, restore with Velero
#   scripts/dr-drill.sh rds [env]         # restore the database in the DR region from replicated backups
#   scripts/dr-drill.sh rds-cleanup [env] # delete the DR copy afterwards (it costs money)
set -euo pipefail
source "$(dirname "$0")/lib.sh"
DRILL="${1:?namespace | rds | rds-cleanup}"
ENV="${2:-dev}"
load_config
K="kubectl --context vetcare-$ENV"
LOG="$ROOT/demo/evidence/dr-drills.log"
mkdir -p "$(dirname "$LOG")"
command -v velero >/dev/null || [[ "$DRILL" != namespace ]] || die "install the velero CLI: brew install velero"

record() { echo "$(date -u +%FT%TZ) $ENV $1 recovered in $2 seconds" | tee -a "$LOG"; }

case "$DRILL" in
namespace)
  say "Taking a fresh backup of namespace vetcare"
  velero --kubecontext "vetcare-$ENV" backup create "drill-$(date +%s)" --include-namespaces vetcare --wait
  BACKUP=$(velero --kubecontext "vetcare-$ENV" backup get -o json | python3 -c 'import sys,json;b=json.load(sys.stdin);items=b.get("items",[b]);print(sorted(items,key=lambda x:x["metadata"]["creationTimestamp"])[-1]["metadata"]["name"])')

  say "Pausing Argo CD self-heal for vetcare-api, so only Velero restores"
  $K -n argocd patch application vetcare-api --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'

  say "DISASTER: deleting namespace vetcare"
  $K delete namespace vetcare --wait=true
  START=$(date +%s)

  say "Restoring from backup $BACKUP"
  velero --kubecontext "vetcare-$ENV" restore create --from-backup "$BACKUP" --wait
  until $K -n vetcare get rollout vetcare-api >/dev/null 2>&1 && \
        [[ "$($K -n vetcare get rollout vetcare-api -o jsonpath='{.status.phase}')" == "Healthy" ]]; do sleep 5; done
  record "namespace-restore" $(( $(date +%s) - START ))

  say "Turning Argo CD self-heal back on"
  $K -n argocd patch application vetcare-api --type merge -p '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}'
  ;;

rds)
  DB="vetcare-$ENV"
  say "Finding replicated backups of $DB in $DR_REGION"
  ARN=$(aws rds describe-db-instance-automated-backups --region "$DR_REGION" \
        --query "DBInstanceAutomatedBackups[?DBInstanceIdentifier=='$DB'].DBInstanceAutomatedBackupsArn | [0]" --output text)
  [[ "$ARN" == "None" || -z "$ARN" ]] && die "No replicated backups in $DR_REGION. Is rds_cross_region_backups = true for $ENV?"
  START=$(date +%s)
  say "Restoring $DB-dr in $DR_REGION to the latest restorable time (this takes a while)"
  aws rds restore-db-instance-to-point-in-time --region "$DR_REGION" \
    --source-db-instance-automated-backups-arn "$ARN" --target-db-instance-identifier "$DB-dr" \
    --use-latest-restorable-time --db-instance-class db.t4g.micro --no-multi-az --no-publicly-accessible >/dev/null
  aws rds wait db-instance-available --region "$DR_REGION" --db-instance-identifier "$DB-dr"
  record "rds-cross-region-restore" $(( $(date +%s) - START ))
  echo "Endpoint: $(aws rds describe-db-instances --region "$DR_REGION" --db-instance-identifier "$DB-dr" --query 'DBInstances[0].Endpoint.Address' --output text)"
  echo "Remember: scripts/dr-drill.sh rds-cleanup $ENV"
  ;;

rds-cleanup)
  aws rds delete-db-instance --region "$DR_REGION" --db-instance-identifier "vetcare-$ENV-dr" --skip-final-snapshot --delete-automated-backups >/dev/null
  echo "Deleting vetcare-$ENV-dr in $DR_REGION"
  ;;
*) die "unknown drill $DRILL" ;;
esac
