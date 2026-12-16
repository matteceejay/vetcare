# AWS permissions for cluster add-ons, given through EKS Pod Identity.
# Each role is tied to one Kubernetes service account.

variable "cluster_name" { type = string }
variable "velero_bucket_arn" { type = string }

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  secrets_prefix = "arn:aws:secretsmanager:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:secret"
}

module "ebs_csi" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                      = "${var.cluster_name}-ebs-csi"
  attach_aws_ebs_csi_policy = true
  associations = {
    this = { cluster_name = var.cluster_name, namespace = "kube-system", service_account = "ebs-csi-controller-sa" }
  }
}

module "alb_controller" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                            = "${var.cluster_name}-alb-controller"
  attach_aws_lb_controller_policy = true
  associations = {
    this = { cluster_name = var.cluster_name, namespace = "kube-system", service_account = "aws-load-balancer-controller" }
  }
}

# External Secrets may only read secrets under teams/, platform/ and the RDS-managed secrets.
module "external_secrets" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                           = "${var.cluster_name}-external-secrets"
  attach_external_secrets_policy = true
  external_secrets_secrets_manager_arns = [
    "${local.secrets_prefix}:teams/*",
    "${local.secrets_prefix}:platform/*",
    "${local.secrets_prefix}:rds!*",
  ]
  external_secrets_create_permission = false
  associations = {
    this = { cluster_name = var.cluster_name, namespace = "external-secrets", service_account = "external-secrets" }
  }
}

module "velero" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                  = "${var.cluster_name}-velero"
  attach_velero_policy  = true
  velero_s3_bucket_arns = [var.velero_bucket_arn]
  associations = {
    this = { cluster_name = var.cluster_name, namespace = "velero", service_account = "velero" }
  }
}

# Kyverno pulls signatures and attestations from ECR to verify images.
module "kyverno" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 2.12"

  name                   = "${var.cluster_name}-kyverno"
  additional_policy_arns = { ecr = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly" }
  associations = {
    admission = { cluster_name = var.cluster_name, namespace = "kyverno", service_account = "kyverno-admission-controller" }
    reports   = { cluster_name = var.cluster_name, namespace = "kyverno", service_account = "kyverno-reports-controller" }
  }
}
