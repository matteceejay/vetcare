#!/usr/bin/env bash
# Shows that a team can only work in its own namespace.
# It logs in as the team's IAM role (created by Terraform from gitops/tenants/teams/<team>.yaml)
# and tries things that should work and things that should be refused.
#
#   scripts/tenant-demo.sh            # dev, team vetcare
#   scripts/tenant-demo.sh dev sre
set -uo pipefail
source "$(dirname "$0")/lib.sh"
ENV="${1:-dev}"
TEAM="${2:-vetcare}"
OTHER=$([[ "$TEAM" == "vetcare" ]] && echo sre || echo vetcare)
load_config

ROLE="arn:aws:iam::${ACCOUNT_ID}:role/vetcare-${ENV}-team-${TEAM}"
KCFG="$(mktemp)"
trap 'rm -f "$KCFG"' EXIT

say "Logging in to the cluster as $ROLE"
aws eks update-kubeconfig --name "$(cluster_name "$ENV")" --role-arn "$ROLE" --kubeconfig "$KCFG" --alias team >/dev/null
k() { echo "\$ kubectl $*"; KUBECONFIG="$KCFG" kubectl "$@" 2>&1 | head -5; echo; }

say "Allowed: work in our own namespace ($TEAM)"
k auth whoami
k -n "$TEAM" get pods
k -n "$TEAM" auth can-i create deployments

say "Refused: another team's namespace ($OTHER)"
k -n "$OTHER" get pods
k -n "$OTHER" get secrets

say "Refused: cluster-wide and guardrail changes"
k get nodes
k create namespace hacker-space
k -n "$TEAM" delete resourcequota team-quota
k -n "$TEAM" auth can-i create rolebindings

say "Refused by Pod Security: a privileged pod in our own namespace"
k -n "$TEAM" run root-shell --image=busybox:1.37 --overrides='{"spec":{"containers":[{"name":"x","image":"busybox:1.37","securityContext":{"privileged":true}}]}}'
