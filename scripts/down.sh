#!/usr/bin/env bash
# Delete one environment and everything that costs money in it.
#
#   scripts/down.sh            # dev
#   scripts/down.sh prod
#   scripts/down.sh dev --all  # also delete the account-wide stack (GitHub roles, budget)
#
# Order matters: load balancers, nodes and disks created by Kubernetes are not in Terraform state,
# so we remove them first, otherwise the VPC cannot be deleted.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

ENV="${1:-dev}"
ALL="${2:-}"
need terraform aws kubectl
load_config
CLUSTER="$(cluster_name "$ENV")"

if aws eks describe-cluster --name "$CLUSTER" >/dev/null 2>&1; then
  kubeconfig "$ENV"
  K="kubectl --context vetcare-$ENV"

  say "Stopping Argo CD so it does not recreate what we delete"
  $K -n argocd scale statefulset argocd-application-controller --replicas=0 || true
  $K -n argocd scale deployment argocd-applicationset-controller --replicas=0 || true

  say "Removing admission webhooks (they could block deletes)"
  for wh in $($K get validatingwebhookconfiguration,mutatingwebhookconfiguration -o name | grep -E 'kyverno|external-?secret|chaos-mesh|opentelemetry' || true); do
    $K delete "$wh" --ignore-not-found || true
  done

  say "Deleting ingresses and LoadBalancer services (removes AWS load balancers)"
  $K delete ingress --all -A --wait=true --timeout=5m || true
  $K get svc -A -o jsonpath='{range .items[?(@.spec.type=="LoadBalancer")]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}' |
    while read -r ns name; do [[ -n "$ns" ]] && $K -n "$ns" delete svc "$name" --wait=true --timeout=5m || true; done

  say "Deleting workload namespaces (removes disks)"
  for ns in $($K get ns -o jsonpath='{.items[*].metadata.name}'); do
    case "$ns" in default|kube-system|kube-public|kube-node-lease|argocd) ;; *) $K delete ns "$ns" --wait=false || true ;; esac
  done

  say "Deleting Karpenter node pools (terminates workload EC2 instances)"
  $K delete nodepools --all --wait=false || true
  for _ in $(seq 1 30); do
    left=$($K get nodeclaims --no-headers 2>/dev/null | wc -l | tr -d ' ')
    [[ "$left" -eq 0 ]] && break
    echo "   waiting for $left Karpenter nodes to terminate"; sleep 20
  done
fi

say "Safety sweep: anything Kubernetes created in AWS for $CLUSTER"
for id in $(aws ec2 describe-instances --filters "Name=tag:karpenter.sh/nodepool,Values=*" "Name=tag:kubernetes.io/cluster/$CLUSTER,Values=owned" \
    "Name=instance-state-name,Values=pending,running,stopped" --query 'Reservations[].Instances[].InstanceId' --output text); do
  echo "   terminating instance $id"; aws ec2 terminate-instances --instance-ids "$id" >/dev/null
done
for arn in $(aws resourcegroupstaggingapi get-resources --resource-type-filters elasticloadbalancing:loadbalancer \
    --tag-filters "Key=elbv2.k8s.aws/cluster,Values=$CLUSTER" --query 'ResourceTagMappingList[].ResourceARN' --output text); do
  echo "   deleting load balancer $arn"; aws elbv2 delete-load-balancer --load-balancer-arn "$arn"
done
sleep 30
for vol in $(aws ec2 describe-volumes --filters "Name=tag:vetcare-cluster,Values=$CLUSTER" "Name=status,Values=available" \
    --query 'Volumes[].VolumeId' --output text); do
  echo "   deleting volume $vol"; aws ec2 delete-volume --volume-id "$vol" || true
done
for tg in $(aws resourcegroupstaggingapi get-resources --resource-type-filters elasticloadbalancing:targetgroup \
    --tag-filters "Key=elbv2.k8s.aws/cluster,Values=$CLUSTER" --query 'ResourceTagMappingList[].ResourceARN' --output text); do
  aws elbv2 delete-target-group --target-group-arn "$tg" || true
done
for sg in $(aws ec2 describe-security-groups --filters "Name=tag:elbv2.k8s.aws/cluster,Values=$CLUSTER" --query 'SecurityGroups[].GroupId' --output text); do
  echo "   deleting security group $sg"; aws ec2 delete-security-group --group-id "$sg" || true
done

say "Terraform destroy ($ENV)"
"$ROOT/scripts/tf.sh" "$ENV" destroy

if [[ "$ALL" == "--all" ]]; then
  say "Terraform destroy (global)"
  "$ROOT/scripts/tf.sh" global destroy
fi

say "Removing the old vetcare-$ENV entry from ~/.kube/config (the cluster and its certificate no longer exist)"
kubectl config delete-context "vetcare-$ENV" >/dev/null 2>&1 || true
kubectl config delete-cluster "arn:aws:eks:$AWS_REGION:$ACCOUNT_ID:cluster/$CLUSTER" >/dev/null 2>&1 || true
kubectl config delete-user "arn:aws:eks:$AWS_REGION:$ACCOUNT_ID:cluster/$CLUSTER" >/dev/null 2>&1 || true

say "Done. $ENV is gone. The Terraform state bucket $STATE_BUCKET is kept (it costs cents)."
