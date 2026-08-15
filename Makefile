SHELL := /bin/bash
REGION := us-east-1
CLUSTER := hpc-slurm-dev
TF := terraform -chdir=terraform
PCLUSTER := .venv/bin/pcluster
GUARDRAILS := $(HOME)/platform-guardrails

.PHONY: help venv test lint substrate config cluster deploy seed demo status costs destroy clean

help:
	@grep -E '^[a-z-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-12s\033[0m %s\n", $$1, $$2}'

venv: ## Install the ParallelCluster CLI
	python3 -m venv .venv
	.venv/bin/pip install -q aws-parallelcluster

test: ## MPI correctness gate, terraform validation, policy gates
	./tests/test_heat2d.sh
	$(TF) fmt -check -recursive
	$(TF) validate
	conftest test --parser hcl2 --combine --policy $(GUARDRAILS)/policy terraform/*.tf
	checkov -d terraform --framework terraform --compact --quiet

lint: ## Shell and YAML checks
	shellcheck scripts/*.sh tests/*.sh
	@[ -f cluster/cluster-config.yaml ] && $(PCLUSTER) configure --help >/dev/null || true

substrate: ## Terraform only: VPC, FSx, S3, IAM, accounting database
	$(TF) init -input=false
	$(TF) apply -input=false -auto-approve

config: ## Render the ParallelCluster config from Terraform outputs
	./scripts/render-config.sh

cluster: config ## Create the Slurm cluster
	$(PCLUSTER) create-cluster \
		--cluster-name $(CLUSTER) \
		--cluster-configuration cluster/cluster-config.yaml \
		--region $(REGION) \
		--rollback-on-failure false
	$(PCLUSTER) describe-cluster --cluster-name $(CLUSTER) --region $(REGION) \
		--query clusterStatus

# FSx has to exist before the cluster attaches to it, and the cluster has to
# exist before anything can be seeded onto the filesystem.
deploy: substrate cluster ## Full deploy
	@echo "cluster creation takes about 10 minutes; poll with 'make status'"

seed: ## Upload input data to the S3 side of the Lustre association
	./scripts/seed-data.sh

demo: ## Run all six demo acts
	./scripts/demo.sh all

status: ## Cluster status and running instances
	@$(PCLUSTER) describe-cluster --cluster-name $(CLUSTER) --region $(REGION) \
		--query '{status:clusterStatus,reason:statusReason}' 2>/dev/null || echo "cluster not found"
	@echo "--- running instances ---"
	@aws ec2 describe-instances --region $(REGION) \
		--filters "Name=tag:parallelcluster:cluster-name,Values=$(CLUSTER)" \
		"Name=instance-state-name,Values=running" \
		--query 'Reservations[].Instances[].[InstanceId,InstanceType,LaunchTime]' --output table

costs: ## What is currently billing
	@echo "FSx Lustre (1.2 TiB SCRATCH_2, ~\$$0.20/hr):"
	@aws fsx describe-file-systems --region $(REGION) \
		--query 'FileSystems[?Tags[?Key==`Project`&&Value==`hpc-slurm-cluster`]].[FileSystemId,Lifecycle,StorageCapacity]' --output table
	@echo "NAT gateway (~\$$0.045/hr) and RDS db.t4g.micro (~\$$0.016/hr) also bill continuously."

# Order matters. The cluster owns compute instances and ENIs inside the VPC
# Terraform created, so deleting the VPC first strands them and the destroy
# hangs on dependencies Terraform cannot see.
destroy: ## Tear down the cluster, then the substrate
	-$(PCLUSTER) delete-cluster --cluster-name $(CLUSTER) --region $(REGION)
	@echo "waiting for cluster deletion (this blocks the VPC destroy)..."
	-@while $(PCLUSTER) describe-cluster --cluster-name $(CLUSTER) --region $(REGION) >/dev/null 2>&1; do \
		printf '.'; sleep 30; \
	done; echo
	$(TF) destroy -input=false -auto-approve
	@echo "=== verifying nothing survived ==="
	@aws ec2 describe-instances --region $(REGION) \
		--filters "Name=tag:Project,Values=hpc-slurm-cluster" \
		"Name=instance-state-name,Values=running,pending" \
		--query 'Reservations[].Instances[].InstanceId' --output text
	@aws fsx describe-file-systems --region $(REGION) \
		--query 'FileSystems[?Tags[?Key==`Project`&&Value==`hpc-slurm-cluster`]].FileSystemId' --output text

clean: ## Remove local artifacts
	rm -rf .venv terraform/.terraform cluster/cluster-config.yaml
