variable "aws_region" {
  description = "Region for the cluster and its storage."
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment suffix applied to resource names."
  type        = string
  default     = "dev"
}

variable "cluster_name" {
  description = "Name shared by the Terraform substrate and the ParallelCluster cluster."
  type        = string
  default     = "hpc-slurm"
}

variable "vpc_cidr" {
  description = "CIDR for the cluster VPC."
  type        = string
  default     = "10.44.0.0/16"
}

variable "compute_az" {
  description = <<-EOT
    Single AZ for compute and FSx. This is not a simplification: MPI ranks
    exchanging messages across an AZ boundary pay both the latency and the
    cross-AZ data transfer charge, and EFA does not work across AZs at all.
    HPC clusters are single-AZ by design.
  EOT
  type        = string
  default     = "us-east-1a"
}

variable "fsx_storage_capacity" {
  description = <<-EOT
    FSx for Lustre scratch capacity in GiB. 1200 is the minimum for
    SCRATCH_2; there is no smaller option. Billed hourly, so a four-hour
    window costs a fraction of the monthly rate.
  EOT
  type        = number
  default     = 1200

  validation {
    condition     = var.fsx_storage_capacity % 1200 == 0
    error_message = "SCRATCH_2 capacity must be a multiple of 1200 GiB."
  }
}

variable "efa_instance_type" {
  description = <<-EOT
    Instance type for the EFA queue. c5n.9xlarge is the cheapest EFA-capable
    type available in us-east-1 at $1.944/hr; hpc7g.4xlarge is cheaper per
    node at $1.683/hr but is Graviton and sits behind a separate HPC service
    quota that is zero by default.
  EOT
  type        = string
  default     = "c5n.9xlarge"
}

variable "compute_instance_type" {
  description = "Instance type for the cheap general queue, where most of the demo runs."
  type        = string
  default     = "c6i.large"
}

variable "efa_max_nodes" {
  description = <<-EOT
    Maximum nodes in the EFA queue. Two is enough to prove multi-node MPI
    over the fabric; at $1.944/hr each this is the line item that dominates
    the cluster's cost, so it stays small.
  EOT
  type        = number
  default     = 2
}

variable "compute_max_nodes" {
  description = "Maximum nodes in the general queue."
  type        = number
  default     = 4
}
