variable "name" { type = string }
variable "kubernetes_version" { type = string }
variable "vpc_id" { type = string }
variable "subnet_ids" { type = list(string) }
variable "system_node_instance_type" { type = string }
variable "system_node_count" { type = number }

variable "admin_arns" {
  description = "IAM principals that get cluster-admin"
  type        = list(string)
}

variable "teams" {
  description = "Team name => IAM role ARN. Each team only gets the Kubernetes group team-<name>."
  type        = map(string)
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.30"

  name               = var.name
  kubernetes_version = var.kubernetes_version

  endpoint_public_access                   = true
  enable_cluster_creator_admin_permissions = false
  enable_irsa                              = false # we use EKS Pod Identity instead

  vpc_id     = var.vpc_id
  subnet_ids = var.subnet_ids

  addons = {
    coredns                = {}
    kube-proxy             = {}
    metrics-server         = {}
    eks-pod-identity-agent = { before_compute = true }
    vpc-cni = {
      before_compute       = true
      configuration_values = jsonencode({ enableNetworkPolicy = "true" })
    }
    aws-ebs-csi-driver = {
      configuration_values = jsonencode({
        controller = { extraVolumeTags = { "vetcare-cluster" = var.name } }
      })
    }
  }

  # Small, stable on-demand group for Karpenter and core add-ons.
  # Everything else runs on Karpenter nodes (Spot + Graviton).
  eks_managed_node_groups = {
    system = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = [var.system_node_instance_type]
      min_size       = var.system_node_count
      max_size       = var.system_node_count + 1
      desired_size   = var.system_node_count
      labels         = { "node-role" = "system" }
    }
  }

  node_security_group_tags = {
    "karpenter.sh/discovery" = var.name
  }

  access_entries = merge(
    {
      for i, arn in var.admin_arns : "admin-${i}" => {
        principal_arn = arn
        policy_associations = {
          admin = {
            policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
            access_scope = { type = "cluster" }
          }
        }
      }
    },
    {
      # Teams get no AWS access policy. Kubernetes RBAC (gitops/tenants) decides what group team-<name> can do.
      for team, arn in var.teams : "team-${team}" => {
        principal_arn     = arn
        kubernetes_groups = ["team-${team}"]
      }
    }
  )
}

module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 21.30"

  cluster_name                    = module.eks.cluster_name
  namespace                       = "kube-system"
  service_account                 = "karpenter"
  create_pod_identity_association = true

  node_iam_role_use_name_prefix = false
  node_iam_role_name            = "${var.name}-karpenter-node"
  node_iam_role_additional_policies = {
    ssm = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
}

output "cluster_name" { value = module.eks.cluster_name }
output "cluster_endpoint" { value = module.eks.cluster_endpoint }
output "cluster_ca" { value = module.eks.cluster_certificate_authority_data }
output "karpenter_queue_name" { value = module.karpenter.queue_name }
output "karpenter_node_role_name" { value = module.karpenter.node_iam_role_name }
