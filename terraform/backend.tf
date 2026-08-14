terraform {
  backend "s3" {
    bucket       = "tf-backend-jord-projs"
    key          = "hpc-slurm-cluster/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
