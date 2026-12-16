environment               = "staging"
vpc_cidr                  = "10.20.0.0/16"
single_nat_gateway        = true
system_node_instance_type = "t3.large"
system_node_count         = 2
capacity_types            = ["spot", "on-demand"]

rds_instance_class       = "db.t4g.micro"
rds_multi_az             = false
rds_deletion_protection  = false
rds_cross_region_backups = false

kyverno_mode     = "Enforce"
enable_backstage = false
enable_chaos     = true
