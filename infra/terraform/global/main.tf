# Account-wide resources, applied once: GitHub OIDC trust, CI roles and a monthly budget.

terraform {
  required_version = ">= 1.10"

  backend "s3" {
    use_lockfile = true
    encrypt      = true
  }

  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.59" }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "vetcare", ManagedBy = "terraform" }
  }
}

variable "region" { type = string }
variable "github_repo" { type = string }

variable "github_sub_prefixes" {
  description = <<-EOT
    How GitHub names this repo inside its OIDC tokens. Classic: repo:owner/name. Repos with GitHub's
    immutable subject format use repo:owner@<owner-id>/name@<repo-id>. scripts/tf.sh reads the right
    value from the GitHub API; both are trusted so either format works.
  EOT
  type        = list(string)
  default     = []
}
variable "create_github_oidc_provider" { type = bool }
variable "alert_email" { type = string }
variable "monthly_budget_usd" { type = number }

data "aws_caller_identity" "current" {}

resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_github_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  sub_prefixes      = distinct(concat(["repo:${var.github_repo}"], var.github_sub_prefixes))
  oidc_provider_arn = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/token.actions.githubusercontent.com"
}

# GitHub Actions gets short-lived AWS credentials through OIDC. No access keys are stored in GitHub.
data "aws_iam_policy_document" "github_trust" {
  for_each = {
    terraform = [for p in local.sub_prefixes : "${p}:*"]                   # PR plans and applies
    ecr       = [for p in local.sub_prefixes : "${p}:ref:refs/heads/main"] # image pushes only from main
  }
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value
    }
  }
}

resource "aws_iam_role" "github_terraform" {
  name               = "vetcare-github-terraform"
  assume_role_policy = data.aws_iam_policy_document.github_trust["terraform"].json
  depends_on         = [aws_iam_openid_connect_provider.github]
}

# Terraform creates VPCs, EKS, IAM and RDS, so it needs wide rights. Narrow this for a real company.
resource "aws_iam_role_policy_attachment" "github_terraform" {
  role       = aws_iam_role.github_terraform.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

resource "aws_iam_role" "github_ecr" {
  name               = "vetcare-github-ecr"
  assume_role_policy = data.aws_iam_policy_document.github_trust["ecr"].json
  depends_on         = [aws_iam_openid_connect_provider.github]
}

resource "aws_iam_role_policy" "github_ecr" {
  name = "push-images"
  role = aws_iam_role.github_ecr.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect = "Allow"
        Action = [
          "ecr:CreateRepository", "ecr:DescribeRepositories", "ecr:PutLifecyclePolicy",
          "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
          "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage",
          "ecr:DescribeImages", "ecr:ListImages"
        ]
        Resource = "arn:aws:ecr:*:${data.aws_caller_identity.current.account_id}:repository/vetcare/*"
      }
    ]
  })
}

resource "aws_budgets_budget" "monthly" {
  name         = "vetcare-monthly"
  budget_type  = "COST"
  limit_amount = var.monthly_budget_usd
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}

output "github_terraform_role_arn" { value = aws_iam_role.github_terraform.arn }
output "github_ecr_role_arn" { value = aws_iam_role.github_ecr.arn }
