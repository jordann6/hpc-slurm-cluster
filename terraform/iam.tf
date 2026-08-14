# ParallelCluster builds its own instance roles, but it accepts additional
# policies to attach. This is the one the cluster nodes need, kept in
# Terraform so the S3 bucket ARN is not copied by hand into the cluster YAML.

data "aws_iam_policy_document" "cluster_s3" {
  statement {
    sid    = "ListDataBucket"
    effect = "Allow"
    actions = [
      "s3:ListBucket",
      "s3:GetBucketLocation",
    ]
    resources = [aws_s3_bucket.data.arn]
  }

  statement {
    sid    = "ReadWriteDataObjects"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:GetObjectVersion",
    ]
    # Scoped to this bucket's objects only. The FSx data repository
    # association needs both prefixes, nothing outside them.
    resources = ["${aws_s3_bucket.data.arn}/*"]
  }
}

resource "aws_iam_policy" "cluster_s3" {
  name        = "${local.name}-cluster-s3"
  description = "S3 access for hpc-slurm-cluster head and compute nodes"
  policy      = data.aws_iam_policy_document.cluster_s3.json
}

# Slurm accounting needs somewhere to put the database credentials. Storing
# them in the cluster YAML would put a password in git.
resource "random_password" "slurmdbd" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "slurmdbd" {
  # checkov:skip=CKV_AWS_149:AWS-managed encryption. A CMK cannot be deleted
  #   immediately and this secret is created and destroyed with the cluster.
  # checkov:skip=CKV2_AWS_57:Rotation is meaningless for a credential whose
  #   lifetime is one afternoon; slurmdbd reads it once at startup.
  name = "${local.name}-slurmdbd"

  # Demo cluster gets torn down repeatedly, and the default 30-day recovery
  # window makes the name unusable on the next deploy.
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "slurmdbd" {
  secret_id     = aws_secretsmanager_secret.slurmdbd.id
  secret_string = random_password.slurmdbd.result
}

data "aws_iam_policy_document" "slurmdbd_read" {
  statement {
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.slurmdbd.arn]
  }
}

resource "aws_iam_policy" "slurmdbd_read" {
  name        = "${local.name}-slurmdbd-read"
  description = "Read the Slurm accounting database password"
  policy      = data.aws_iam_policy_document.slurmdbd_read.json
}
