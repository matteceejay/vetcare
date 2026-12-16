output "cluster_name" { value = module.eks.cluster_name }
output "rds_host" { value = module.rds.host }
output "rds_identifier" { value = module.rds.identifier }
output "velero_bucket" { value = module.backup.bucket }
output "team_role_arns" { value = { for k, r in aws_iam_role.team : k => r.arn } }
