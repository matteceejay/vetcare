variable "environment" { type = string }
variable "region" { type = string }
variable "dr_region" { type = string }
variable "github_repo" { type = string }

variable "git_branch" {
  type    = string
  default = "main"
}

variable "admin_arns" {
  description = "IAM principals with cluster-admin (set by scripts/tf.sh from ADMIN_ROLE_ARN)"
  type        = list(string)
  default     = []
}

variable "kubernetes_version" {
  type    = string
  default = "1.36"
}

variable "vpc_cidr" { type = string }
variable "single_nat_gateway" { type = bool }
variable "system_node_instance_type" { type = string }
variable "system_node_count" { type = number }

variable "capacity_types" {
  description = "Karpenter capacity types for workload nodes"
  type        = list(string)
}

variable "rds_instance_class" { type = string }
variable "rds_multi_az" { type = bool }
variable "rds_deletion_protection" { type = bool }
variable "rds_cross_region_backups" { type = bool }

variable "kyverno_mode" {
  description = "Audit only reports policy failures, Enforce blocks them"
  type        = string
}

variable "enable_backstage" { type = bool }
variable "enable_chaos" { type = bool }

variable "enable_datadog" {
  description = "Also send traces and logs to Datadog (needs secret platform/datadog-api-key)"
  type        = bool
  default     = false
}

# Chart versions in one place. Check for newer ones before a real rollout.
variable "karpenter_version" {
  type    = string
  default = "1.15.4"
}
variable "argocd_chart_version" {
  type    = string
  default = "10.20.12"
}
variable "argocd_apps_chart_version" {
  type    = string
  default = "2.0.10"
}
