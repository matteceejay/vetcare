terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      configuration_aliases = [aws.dr]
    }
  }
}

variable "name" { type = string }
variable "vpc_id" { type = string }
variable "vpc_cidr" { type = string }
variable "subnet_ids" { type = list(string) }
variable "instance_class" { type = string }
variable "multi_az" { type = bool }
variable "deletion_protection" { type = bool }
variable "cross_region_backups" {
  description = "Copy automated backups to the DR region"
  type        = bool
}

resource "aws_db_subnet_group" "this" {
  name       = var.name
  subnet_ids = var.subnet_ids
}

resource "aws_security_group" "this" {
  name        = "${var.name}-rds"
  description = "Postgres access from inside the VPC"
  vpc_id      = var.vpc_id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }
}

resource "aws_db_instance" "this" {
  identifier     = var.name
  engine         = "postgres"
  engine_version = "17"
  instance_class = var.instance_class

  allocated_storage     = 20
  max_allocated_storage = 100
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name                     = "platform"
  username                    = "platform_admin"
  manage_master_user_password = true # password lives in AWS Secrets Manager, rotated by RDS

  multi_az               = var.multi_az
  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.this.id]

  backup_retention_period    = 7
  delete_automated_backups   = true
  skip_final_snapshot        = !var.deletion_protection
  final_snapshot_identifier  = var.deletion_protection ? "${var.name}-final" : null
  deletion_protection        = var.deletion_protection
  auto_minor_version_upgrade = true
  apply_immediately          = true
}

# Disaster recovery: replicate automated backups (snapshots + transaction logs) to a second region.
resource "aws_kms_key" "dr" {
  count                   = var.cross_region_backups ? 1 : 0
  provider                = aws.dr
  description             = "${var.name} cross-region RDS backups"
  deletion_window_in_days = 7
}

resource "aws_db_instance_automated_backups_replication" "dr" {
  count                  = var.cross_region_backups ? 1 : 0
  provider               = aws.dr
  source_db_instance_arn = aws_db_instance.this.arn
  kms_key_id             = aws_kms_key.dr[0].arn
  retention_period       = 7
}

output "host" { value = aws_db_instance.this.address }
output "master_secret_arn" { value = aws_db_instance.this.master_user_secret[0].secret_arn }
output "identifier" { value = aws_db_instance.this.identifier }
