output "vpc_id" {
  value       = aws_vpc.this.id
  description = "Cluster VPC."
}

output "head_subnet_id" {
  value       = aws_subnet.compute.id
  description = "Private subnet for the head node; reached over SSM, no public IP."
}

output "compute_subnet_id" {
  value       = aws_subnet.compute.id
  description = "Private, single-AZ subnet for compute and FSx."
}

output "efa_security_group_id" {
  value       = aws_security_group.efa.id
  description = "Self-referencing security group required by the EFA fabric."
}

output "placement_group_name" {
  value       = aws_placement_group.compute.name
  description = "Cluster placement group for low-latency MPI."
}

output "fsx_file_system_id" {
  value       = aws_fsx_lustre_file_system.scratch.id
  description = "FSx for Lustre scratch filesystem."
}

output "fsx_mount_name" {
  value       = aws_fsx_lustre_file_system.scratch.mount_name
  description = "Lustre mount name, needed by the mount command."
}

output "data_bucket" {
  value       = aws_s3_bucket.data.bucket
  description = "Durable S3 bucket behind the Lustre data repository associations."
}

output "cluster_s3_policy_arn" {
  value       = aws_iam_policy.cluster_s3.arn
  description = "Attach to the cluster nodes via ParallelCluster AdditionalIamPolicies."
}

output "slurmdbd_policy_arn" {
  value       = aws_iam_policy.slurmdbd_read.arn
  description = "Lets the head node read the accounting database password."
}

output "slurmdbd_endpoint" {
  value       = aws_db_instance.slurmdbd.address
  description = "Slurm accounting database host."
}

output "slurmdbd_secret_arn" {
  value       = aws_secretsmanager_secret.slurmdbd.arn
  description = "Secrets Manager ARN holding the accounting database password."
}

# Rendered into the ParallelCluster config so no id is ever copied by hand.
output "pcluster_config_values" {
  description = "Values consumed by scripts/render-config.sh."
  value = {
    region           = var.aws_region
    head_subnet      = aws_subnet.compute.id
    compute_subnet   = aws_subnet.compute.id
    security_group   = aws_security_group.efa.id
    placement_group  = aws_placement_group.compute.name
    fsx_id           = aws_fsx_lustre_file_system.scratch.id
    s3_policy_arn    = aws_iam_policy.cluster_s3.arn
    dbd_policy_arn   = aws_iam_policy.slurmdbd_read.arn
    slurmdbd_host    = aws_db_instance.slurmdbd.address
    slurmdbd_secret  = aws_secretsmanager_secret.slurmdbd.arn
    data_bucket      = aws_s3_bucket.data.bucket
    efa_instance     = var.efa_instance_type
    compute_instance = var.compute_instance_type
    efa_max_nodes    = var.efa_max_nodes
    compute_max      = var.compute_max_nodes
  }
}
