environment               = "prod"
vpc_cidr                  = "10.30.0.0/16"
single_nat_gateway        = false # one NAT per AZ so losing one AZ does not cut egress
system_node_instance_type = "t3.large"
system_node_count         = 3
capacity_types            = ["spot", "on-demand"]

rds_instance_class       = "db.t4g.small"
rds_multi_az             = true
rds_deletion_protection  = false # set true for a real production database
rds_cross_region_backups = true

kyverno_mode     = "Enforce"
enable_backstage = false
enable_chaos     = false
