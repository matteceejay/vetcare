#!/usr/bin/env bash
# Run Terraform for one stack with the right state file and variables.
#
#   scripts/tf.sh global  plan|apply|destroy
#   scripts/tf.sh dev     plan|apply|destroy|output     (also staging, prod)
#
# Used by scripts/up.sh, scripts/down.sh and the GitHub Actions workflows.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

STACK="${1:?stack: global, dev, staging or prod}"
ACTION="${2:?action: plan, apply, destroy or output}"
shift 2

need terraform aws
load_config
ensure_state_bucket

export TF_IN_AUTOMATION=1
export TF_VAR_region="$AWS_REGION"
export TF_VAR_github_repo="$GITHUB_REPO"

if [[ "$STACK" == "global" ]]; then
  DIR="$TF/global"
  KEY="global/terraform.tfstate"
  export TF_VAR_create_github_oidc_provider="$CREATE_GITHUB_OIDC_PROVIDER"
  export TF_VAR_alert_email="$ALERT_EMAIL"
  export TF_VAR_monthly_budget_usd="$MONTHLY_BUDGET_USD"
  # The repo name GitHub puts in OIDC tokens (immutable format, e.g. repo:owner@123/name@456), if the gh CLI can read it
  SUB_PREFIX="$(gh api "repos/$GITHUB_REPO/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty' 2>/dev/null || true)"
  if [[ -n "$SUB_PREFIX" ]]; then
    export TF_VAR_github_sub_prefixes="[\"$SUB_PREFIX\"]"
    echo "GitHub OIDC subject prefix: $SUB_PREFIX"
  fi
  VAR_FILE=()
else
  [[ "$STACK" =~ ^(dev|staging|prod)$ ]] || die "unknown stack $STACK"
  DIR="$TF/live"
  KEY="live/$STACK/terraform.tfstate"
  export TF_VAR_dr_region="$DR_REGION"
  export TF_VAR_git_branch="$GIT_BRANCH"
  if [[ -n "${GITHUB_ACTIONS:-}" && -z "${ADMIN_ROLE_ARN:-}" ]]; then
    die "Set the GitHub variable ADMIN_ROLE_ARN, or CI would remove your own cluster-admin access"
  fi
  export TF_VAR_admin_arns="[\"$(admin_arn)\"]"
  VAR_FILE=(-var-file="envs/$STACK.tfvars")
fi

cd "$DIR"
terraform init -input=false -reconfigure \
  -backend-config="bucket=$STATE_BUCKET" \
  -backend-config="key=$KEY" \
  -backend-config="region=$AWS_REGION" >/dev/null

case "$ACTION" in
  plan)    terraform plan -input=false -no-color ${VAR_FILE[@]+"${VAR_FILE[@]}"} -out=tfplan "$@" ;;
  apply)   terraform apply -input=false -auto-approve ${VAR_FILE[@]+"${VAR_FILE[@]}"} "$@" ;;
  destroy) terraform destroy -input=false -auto-approve ${VAR_FILE[@]+"${VAR_FILE[@]}"} "$@" ;;
  output)  terraform output "$@" ;;
  *)       die "unknown action $ACTION" ;;
esac
