# VPC flow logs to S3.
#
# Delivered to S3 rather than CloudWatch Logs: the cluster generates a lot of
# east-west MPI traffic, CloudWatch ingest is billed per GB, and a chatty
# all-reduce would make the logs cost more than the compute. S3 with a
# one-day lifecycle keeps the audit trail without the surprise.

resource "aws_s3_bucket" "flow_logs" {
  # checkov:skip=CKV_AWS_21:Versioning on a bucket whose objects expire after
  #   one day would retain noncurrent copies of logs nobody reads, at cost.
  # checkov:skip=CKV_AWS_18:Access logging on the log bucket is circular; it
  #   needs a third bucket to log the second one's reads.
  # checkov:skip=CKV_AWS_144:Cross-region replication for one day of REJECT
  #   records from a cluster that lives an afternoon.
  # checkov:skip=CKV_AWS_145:AES256 is set below. A KMS CMK bills per request
  #   on every flow log delivery and lingers 7 to 30 days after destroy.
  # checkov:skip=CKV2_AWS_62:Nothing subscribes to events on this bucket.
  bucket        = "${local.name}-flowlogs-${random_id.suffix.hex}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "flow_logs" {
  bucket                  = aws_s3_bucket.flow_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  rule {
    id     = "expire-flow-logs"
    status = "Enabled"

    filter {}

    expiration {
      days = 1
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

resource "aws_flow_log" "this" {
  log_destination      = aws_s3_bucket.flow_logs.arn
  log_destination_type = "s3"
  traffic_type         = "REJECT"
  vpc_id               = aws_vpc.this.id

  # REJECT only. ACCEPT traffic on an MPI cluster is millions of intra-cluster
  # flows per job and tells you nothing; rejects are the ones that indicate a
  # misconfigured security group or something probing the subnet.

  tags = { Name = "${local.name}-flowlogs" }
}
