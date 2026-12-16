# Shared helpers for the scripts in this folder. Not meant to be run directly.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TF="$ROOT/infra/terraform"

say()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

need() {
  for tool in "$@"; do command -v "$tool" >/dev/null || die "'$tool' is not installed"; done
}

# Load config.env. Variables already set in the shell (for example in GitHub Actions) win.
load_config() {
  while IFS='=' read -r key value; do
    [[ -z "$key" || "$key" == \#* ]] && continue
    value="${value%%#*}"
    value="$(echo "$value" | xargs)"
    if [[ -z "${!key:-}" ]]; then export "$key=$value"; fi
  done < "$ROOT/config.env"
  [[ "$GITHUB_REPO" == your-github-user/* ]] && die "Set GITHUB_REPO in config.env first"
  export AWS_REGION AWS_DEFAULT_REGION="$AWS_REGION"
  ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" || die "Not logged in to AWS (run: aws sso login or aws configure)"
  STATE_BUCKET="vetcare-tfstate-${ACCOUNT_ID}-${AWS_REGION}"
}

# The IAM role/user that should be cluster-admin. Turns an assumed-role session ARN into the role ARN.
admin_arn() {
  if [[ -n "${ADMIN_ROLE_ARN:-}" ]]; then echo "$ADMIN_ROLE_ARN"; return; fi
  local arn role
  arn="$(aws sts get-caller-identity --query Arn --output text)"
  if [[ "$arn" == *":assumed-role/"* ]]; then
    role="$(echo "$arn" | cut -d/ -f2)"
    arn="$(aws iam get-role --role-name "$role" --query Role.Arn --output text)"
  fi
  echo "$arn"
}

# Remote state: one S3 bucket (versioned, encrypted, private) with native S3 locking.
ensure_state_bucket() {
  if aws s3api head-bucket --bucket "$STATE_BUCKET" 2>/dev/null; then return; fi
  say "Creating Terraform state bucket $STATE_BUCKET"
  if [[ "$AWS_REGION" == "us-east-1" ]]; then
    aws s3api create-bucket --bucket "$STATE_BUCKET" >/dev/null
  else
    aws s3api create-bucket --bucket "$STATE_BUCKET" --create-bucket-configuration "LocationConstraint=$AWS_REGION" >/dev/null
  fi
  aws s3api put-bucket-versioning --bucket "$STATE_BUCKET" --versioning-configuration Status=Enabled
  aws s3api put-public-access-block --bucket "$STATE_BUCKET" \
    --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
}

cluster_name() { echo "vetcare-$1"; }

kubeconfig() {
  aws eks update-kubeconfig --name "$(cluster_name "$1")" --region "$AWS_REGION" --alias "vetcare-$1" >/dev/null
}
