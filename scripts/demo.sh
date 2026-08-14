#!/usr/bin/env bash
#
# The six demo acts. Acts 2 onward run ON THE HEAD NODE; act 1 and the
# teardown check run locally.
#
# Usage: ./scripts/demo.sh <act|all>
#
# Commands passed to on_head are single-quoted on purpose: they must reach the
# head node unexpanded and be evaluated there, not locally. Same for the JMESPath
# --query expressions, whose backticks are JMESPath literals rather than shell.
# shellcheck disable=SC2016

set -euo pipefail

CLUSTER="${CLUSTER_NAME:-hpc-slurm-dev}"
REGION="${AWS_REGION:-us-east-1}"

banner() { printf '\n\033[1m=== %s ===\033[0m\n' "$*"; }
note() { printf '  %s\n' "$*"; }

on_head() {
	# SSM rather than SSH: no key material, no port 22 open to the internet.
	local head_id
	head_id=$(aws ec2 describe-instances --region "$REGION" \
		--filters "Name=tag:Name,Values=HeadNode" \
		"Name=tag:parallelcluster:cluster-name,Values=${CLUSTER}" \
		"Name=instance-state-name,Values=running" \
		--query 'Reservations[0].Instances[0].InstanceId' --output text)

	if [[ "$head_id" == "None" || -z "$head_id" ]]; then
		echo "head node not found for cluster ${CLUSTER}" >&2
		return 1
	fi

	aws ssm start-session --region "$REGION" --target "$head_id" \
		--document-name AWS-StartInteractiveCommand \
		--parameters "command=[\"sudo -u ec2-user bash -lc '$1'\"]"
}

# Act 1: an idle cluster costs almost nothing, because MinCount is 0 and no
# compute node exists until a job asks for one.
act1_idle() {
	banner "Act 1: idle cluster holds no compute capacity"

	note "instances currently running for this cluster:"
	aws ec2 describe-instances --region "$REGION" \
		--filters "Name=tag:parallelcluster:cluster-name,Values=${CLUSTER}" \
		"Name=instance-state-name,Values=running" \
		--query 'Reservations[].Instances[].[InstanceId,InstanceType,Tags[?Key==`Name`].Value|[0]]' \
		--output table

	note "only the head node should appear. Both queues sit at MinCount 0,"
	note "so the EFA nodes at \$1.94/hr each are not billing anything yet."
}

# Act 2: Slurm's power-save plugin provisions real EC2 capacity in response to
# a queued job, then gives it back.
act2_autoscale() {
	banner "Act 2: the queue provisions hardware on demand"
	on_head 'sinfo -o "%20P %10a %10l %6D %10T %N"'
	on_head 'sbatch --partition=compute --nodes=2 --wrap="srun hostname" && sleep 5 && squeue'
	note "nodes move idle~ (powered down) -> alloc# (booting) -> alloc"
	note "the ~ and # suffixes are the power-save plugin, not an error"
}

# Act 3: the parallel filesystem, and specifically the data repository
# association that makes S3 look like a POSIX directory.
act3_lustre() {
	banner "Act 3: FSx for Lustre and the S3 data repository association"
	on_head 'df -h /scratch && lfs df -h /scratch'

	note "input files are visible without ever being copied:"
	on_head 'ls -la /scratch/input/ | head'

	note "contents stream in on first read (HSM state changes released -> exists):"
	on_head 'lfs hsm_state /scratch/input/grid-1.dat; head -c 60 /scratch/input/grid-1.dat; echo; lfs hsm_state /scratch/input/grid-1.dat'

	note "striping is what makes it parallel rather than just shared:"
	on_head 'lfs getstripe /scratch/input/ 2>/dev/null | head -20'
}

# Act 4: the interconnect comparison. Same binary, same grid, same rank
# layout, different fabric.
act4_fabric() {
	banner "Act 4: EFA versus ENA on an identical stencil"

	note "building the stencil on the head node:"
	on_head 'cd /scratch && module load openmpi && mpicc -O3 -Wall -o heat2d /scratch/src/heat2d.c -lm && echo built'

	note "baseline over ENA:"
	on_head 'cd /scratch && sbatch --wait /scratch/src/heat2d-compute.sbatch && tail -6 /scratch/results/heat2d-ena-*.out'

	note "same job over the EFA fabric:"
	on_head 'cd /scratch && sbatch --wait /scratch/src/heat2d-efa.sbatch && tail -6 /scratch/results/heat2d-efa-*.out'

	note "the number that matters is comm_fraction. Wall time varies with"
	note "instance size; the share of it spent waiting on halo exchange is"
	note "what the interconnect actually changes."
}

# Act 5: accounting and fair-share, which is what makes a cluster shareable.
act5_fairshare() {
	banner "Act 5: accounting, fair-share, and a QoS ceiling"

	note "usage recorded per account:"
	on_head 'sacct --starttime=today --format=JobID,JobName,Account,Partition,AllocCPUS,Elapsed,State'

	note "fair-share shares and consumed usage:"
	on_head 'sshare -a'

	note "research holds 70 shares against ops at 30, so an ops job submitted"
	note "after research has been consuming gets scheduled ahead of it"

	note "the QoS ceiling refuses an oversized job rather than running it:"
	on_head 'sbatch --qos=capped --partition=efa --nodes=2 --ntasks-per-node=36 --time=02:00:00 --wrap="hostname" || echo "rejected as expected (MaxWall 01:00:00)"'
}

# Act 6: scale-down. The cluster gives the capacity back without being asked.
act6_scaledown() {
	banner "Act 6: idle compute is reclaimed automatically"
	note "ScaledownIdletime is 5 minutes. Waiting for the queue to drain..."

	on_head 'squeue'
	note "watching node states settle back to idle~ (powered down):"
	on_head 'for i in $(seq 1 8); do sinfo -o "%20P %6D %10T %N"; sleep 45; done'

	note "surviving instances (head node only, if scale-down worked):"
	aws ec2 describe-instances --region "$REGION" \
		--filters "Name=tag:parallelcluster:cluster-name,Values=${CLUSTER}" \
		"Name=instance-state-name,Values=running" \
		--query 'Reservations[].Instances[].[InstanceId,InstanceType]' --output table
}

case "${1:-all}" in
	1 | idle) act1_idle ;;
	2 | autoscale) act2_autoscale ;;
	3 | lustre) act3_lustre ;;
	4 | fabric) act4_fabric ;;
	5 | fairshare) act5_fairshare ;;
	6 | scaledown) act6_scaledown ;;
	all)
		act1_idle
		act2_autoscale
		act3_lustre
		act4_fabric
		act5_fairshare
		act6_scaledown
		;;
	*)
		echo "usage: $0 {1..6|all}" >&2
		exit 2
		;;
esac
