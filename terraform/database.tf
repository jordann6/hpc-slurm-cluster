# Slurm accounting database.
#
# Without slurmdbd, `sacct` returns nothing and there is no fair-share history,
# no per-account usage, and no way to answer "who burned the cluster last
# month". That reporting is most of what distinguishes a managed HPC cluster
# from a pile of instances running a scheduler, so it is worth the $0.016/hr
# this instance costs.

resource "aws_db_subnet_group" "slurmdbd" {
  name = "${local.name}-slurmdbd"

  # RDS demands two AZs for a subnet group even on a single-AZ instance, so
  # this is the one place the single-AZ rule bends. The instance itself lands
  # in the compute AZ.
  subnet_ids = [aws_subnet.compute.id, aws_subnet.public_secondary.id]

  tags = { Name = "${local.name}-slurmdbd" }
}

resource "aws_security_group" "slurmdbd" {
  name        = "${local.name}-slurmdbd"
  description = "Slurm accounting database"
  vpc_id      = aws_vpc.this.id

  tags = { Name = "${local.name}-slurmdbd" }
}

resource "aws_vpc_security_group_ingress_rule" "slurmdbd" {
  security_group_id = aws_security_group.slurmdbd.id
  # Only the cluster nodes reach the database, and only on the MySQL port.
  referenced_security_group_id = aws_security_group.efa.id
  from_port                    = 3306
  to_port                      = 3306
  ip_protocol                  = "tcp"
  description                  = "MySQL from cluster nodes only"
}

resource "aws_db_instance" "slurmdbd" {
  identifier     = "${local.name}-slurmdbd"
  engine         = "mysql"
  engine_version = "8.0"
  instance_class = "db.t4g.micro"

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true

  db_name  = "slurm_acct_db"
  username = "slurmadmin"
  password = random_password.slurmdbd.result

  db_subnet_group_name   = aws_db_subnet_group.slurmdbd.name
  vpc_security_group_ids = [aws_security_group.slurmdbd.id]
  publicly_accessible    = false

  # Demo cluster. A final snapshot would survive the destroy and keep billing.
  skip_final_snapshot = true
  deletion_protection = false

  backup_retention_period = 0
  multi_az                = false

  # checkov:skip=CKV_AWS_133:Backups are off deliberately; a retention window
  #   would keep billing after the cluster is destroyed and there is nothing
  #   in the accounting database worth restoring.
  # checkov:skip=CKV2_AWS_60:Copy-tags-to-snapshots is moot with backups off.
  # checkov:skip=CKV_AWS_293:Deletion protection is off deliberately. This
  #   cluster is built to be destroyed the same day, and protection would make
  #   `make destroy` fail rather than keep anything worth keeping.
  # checkov:skip=CKV_AWS_226:Auto minor version upgrades are irrelevant on an
  #   instance whose lifetime is measured in hours.
  # checkov:skip=CKV_AWS_353:Performance Insights bills separately and adds
  #   nothing to a demo whose database holds a few hundred accounting rows.
  # checkov:skip=CKV_AWS_129:Database log exports to CloudWatch would outlive
  #   the destroy and bill for logs nobody reads.
  # checkov:skip=CKV_AWS_157:Multi-AZ contradicts the single-AZ design; see
  #   the compute_az variable.
  # checkov:skip=CKV_AWS_118:Enhanced monitoring adds per-instance cost for a
  #   database that exists for one afternoon.
  # checkov:skip=CKV_AWS_161:IAM database authentication is not supported by
  #   slurmdbd, which reads a password from its own config file.
  apply_immediately = true
}

# RDS subnet groups need a second AZ. Nothing else uses this subnet.
resource "aws_subnet" "public_secondary" {
  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 2)
  availability_zone = data.aws_availability_zones.available.names[1]

  tags = { Name = "${local.name}-secondary" }
}

data "aws_availability_zones" "available" {
  state = "available"
}
