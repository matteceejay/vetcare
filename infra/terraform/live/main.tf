# One root module for every environment. The environment comes from envs/<env>.tfvars
# and each environment keeps its own state file (see scripts/tf.sh).

terraform {
  required_version = ">= 1.10"

  backend "s3" {
    # bucket and key are passed by scripts/tf.sh
    use_lockfile = true
    encrypt      = true
  }

  required_providers {
    aws  = { source = "hashicorp/aws", version = "~> 6.59" }
    helm = { source = "hashicorp/helm", version = "~> 3.1" }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "vetcare", Environment = var.environment, ManagedBy = "terraform" }
  }
}

provider "aws" {
  alias  = "dr"
  region = var.dr_region
  default_tags {
    tags = { Project = "vetcare", Environment = var.environment, ManagedBy = "terraform" }
  }
}

provider "helm" {
  kubernetes = {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_ca)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region]
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  name = "vetcare-${var.environment}"

  # Teams are defined once, in gitops/tenants/teams/*.yaml, and used by both Terraform and Argo CD.
  teams_dir = "${path.root}/../../../gitops/tenants/teams"
  teams     = { for f in fileset(local.teams_dir, "*.yaml") : trimsuffix(f, ".yaml") => yamldecode(file("${local.teams_dir}/${f}")) }

  github_terraform_role = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/vetcare-github-terraform"
  admin_arns            = distinct(concat(var.admin_arns, [local.github_terraform_role]))
}

# IAM role per team. Whoever assumes it can only touch the team's namespace (see docs/kubsetup.md).
resource "aws_iam_role" "team" {
  for_each = local.teams
  name     = "${local.name}-team-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
    }]
  })
}

resource "aws_iam_role_policy" "team_describe_cluster" {
  for_each = local.teams
  name     = "describe-cluster"
  role     = aws_iam_role.team[each.key].id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Action = "eks:DescribeCluster", Resource = "*" }]
  })
}

module "vpc" {
  source             = "../modules/vpc"
  name               = local.name
  cidr               = var.vpc_cidr
  single_nat_gateway = var.single_nat_gateway
}

module "eks" {
  source                    = "../modules/eks"
  name                      = local.name
  kubernetes_version        = var.kubernetes_version
  vpc_id                    = module.vpc.vpc_id
  subnet_ids                = module.vpc.private_subnet_ids
  system_node_instance_type = var.system_node_instance_type
  system_node_count         = var.system_node_count
  admin_arns                = local.admin_arns
  teams                     = { for k, r in aws_iam_role.team : k => r.arn }
}

module "backup" {
  source = "../modules/backup"
  name   = local.name
}

module "addons_iam" {
  source            = "../modules/addons-iam"
  cluster_name      = module.eks.cluster_name
  velero_bucket_arn = module.backup.bucket_arn
}

module "rds" {
  source    = "../modules/rds"
  providers = { aws = aws, aws.dr = aws.dr }

  name                 = local.name
  vpc_id               = module.vpc.vpc_id
  vpc_cidr             = module.vpc.vpc_cidr
  subnet_ids           = module.vpc.private_subnet_ids
  instance_class       = var.rds_instance_class
  multi_az             = var.rds_multi_az
  deletion_protection  = var.rds_deletion_protection
  cross_region_backups = var.rds_cross_region_backups
}

module "platform" {
  source = "../modules/platform"

  cluster_name              = module.eks.cluster_name
  karpenter_queue_name      = module.eks.karpenter_queue_name
  karpenter_version         = var.karpenter_version
  argocd_chart_version      = var.argocd_chart_version
  argocd_apps_chart_version = var.argocd_apps_chart_version
  repo_url                  = "https://github.com/${var.github_repo}.git"
  git_branch                = var.git_branch

  # Everything Argo CD needs to know about this environment
  platform_values = {
    env            = var.environment
    clusterName    = module.eks.cluster_name
    region         = var.region
    accountId      = data.aws_caller_identity.current.account_id
    vpcId          = module.vpc.vpc_id
    lbSubnetCidrs  = module.vpc.public_subnet_cidrs # where the ALB lives; the only outside source allowed into team namespaces
    repoURL        = "https://github.com/${var.github_repo}.git"
    githubRepo     = var.github_repo
    targetRevision = var.git_branch
    karpenter      = { nodeRole = module.eks.karpenter_node_role_name, capacityTypes = var.capacity_types }
    rds            = { host = module.rds.host, secretArn = module.rds.master_secret_arn }
    velero         = { bucket = module.backup.bucket }
    kyvernoMode    = var.kyverno_mode
    features       = { backstage = var.enable_backstage, chaos = var.enable_chaos, datadog = var.enable_datadog }
  }

  depends_on = [module.addons_iam, module.eks]
}
