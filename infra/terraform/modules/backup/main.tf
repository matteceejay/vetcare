# S3 bucket that Velero writes Kubernetes backups to.

variable "name" { type = string }

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "velero" {
  bucket        = "${var.name}-velero-${data.aws_caller_identity.current.account_id}"
  force_destroy = true # lets scripts/down.sh remove it; turn off for real production
}

resource "aws_s3_bucket_versioning" "velero" {
  bucket = aws_s3_bucket.velero.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_public_access_block" "velero" {
  bucket                  = aws_s3_bucket.velero.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "velero" {
  bucket = aws_s3_bucket.velero.id
  rule {
    id     = "expire-old-backups"
    status = "Enabled"
    filter {}
    expiration { days = 30 }
    noncurrent_version_expiration { noncurrent_days = 7 }
  }
}

output "bucket" { value = aws_s3_bucket.velero.bucket }
output "bucket_arn" { value = aws_s3_bucket.velero.arn }
