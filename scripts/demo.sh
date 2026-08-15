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

	# AWS-RunShellScript rather than an interactive session. The demo runs
	# unattended, and start-session needs both a TTY and the separately
	# installed session-manager-plugin; send-command needs neither.
	#
	# --parameters must be JSON: the CLI's shorthand parser treats % as a
	# format directive and rejects every sinfo/squeue -o string in this file.
	local params cmd_id status err waited=0
	#
	# The cd matters: send-command inherits the SSM agent's working directory,
	# which ec2-user cannot write to. A batch job submitted from there dies on
	# WTERMSIG 53 before it runs, because Slurm cannot create the job's output
	# file in the submit directory.
	params=$(python3 -c 'import json,shlex,sys; print(json.dumps({"commands": ["sudo -u ec2-user bash -lc " + shlex.quote("cd \"$HOME\" && " + sys.argv[1])], "executionTimeout": ["3600"]}))' "$1")

	cmd_id=$(aws ssm send-command --region "$REGION" --instance-ids "$head_id" \
		--document-name AWS-RunShellScript \
		--parameters "$params" \
		--query 'Command.CommandId' --output text)

	# Jobs here wait on node provisioning and MPI runs, minutes at a time. The
	# built-in command-executed waiter gives up at 100s, so poll directly.
	while true; do
		status=$(aws ssm get-command-invocation --region "$REGION" \
			--command-id "$cmd_id" --instance-id "$head_id" \
			--query 'Status' --output text 2>/dev/null || echo Pending)
		case "$status" in
		Success | Failed | Cancelled | TimedOut) break ;;
		esac
		if ((waited >= 3600)); then
			echo "timed out waiting for command on head node" >&2
			break
		fi
		sleep 10
		waited=$((waited + 10))
	done

	aws ssm get-command-invocation --region "$REGION" \
		--command-id "$cmd_id" --instance-id "$head_id" \
		--query 'StandardOutputContent' --output text

	err=$(aws ssm get-command-invocation --region "$REGION" \
		--command-id "$cmd_id" --instance-id "$head_id" \
		--query 'StandardErrorContent' --output text)
	if [[ -n "$err" && "$err" != "None" ]]; then
		echo "$err" >&2
	fi

	[[ "$status" == "Success" ]]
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

	# The sources arrive through the data repository association as
	# /scratch/input/src. Copy them out because compiling and writing job
	# output inside the imported prefix would export build artifacts back to
	# the input bucket.
	# /scratch/results is created root-owned 0755 by the data repository
	# association, but jobs run as ec2-user and both sbatch scripts send
	# --output there. Without this the jobs die before the first line runs.
	note "staging sources from the imported prefix:"
	on_head 'sudo mkdir -p /scratch/results && sudo chmod 1777 /scratch/results && mkdir -p /scratch/src && cp /scratch/input/src/* /scratch/src/ && ls /scratch/src'

	note "building the stencil on the head node:"
	on_head 'cd /scratch && module load openmpi && mpicc -O3 -Wall -o heat2d /scratch/src/heat2d.c -lm && echo built'

	note "baseline over ENA:"
	# tail -n 6 on the newest file only. The obsolete tail -6 form errors out
	# the moment the glob matches more than one run's output, and a rerun on a
	# live cluster always leaves an older .out behind.
	on_head 'cd /scratch && sbatch --wait /scratch/src/heat2d-compute.sbatch && tail -n 6 "$(ls -t /scratch/results/heat2d-ena-*.out | head -1)"'

	note "same job over the EFA fabric:"
	on_head 'cd /scratch && sbatch --wait /scratch/src/heat2d-efa.sbatch && tail -n 6 "$(ls -t /scratch/results/heat2d-efa-*.out | head -1)"'

	note "the number that matters is comm_fraction. Wall time varies with"
	note "instance size; the share of it spent waiting on halo exchange is"
	note "what the interconnect actually changes."
}

# Act 5: accounting and fair-share, which is what makes a cluster shareable.
act5_fairshare() {
	banner "Act 5: accounting, fair-share, and a QoS ceiling"

	# The accounting hierarchy is not part of the cluster template, so without
	# this the accounts, the 70/30 split, and the capped QoS below simply do
	# not exist: jobs land in pcdefault and the ceiling never fires.
	note "ensuring the accounting hierarchy exists:"
	on_head 'sudo bash /scratch/input/src/setup-accounting.sh hpc-slurm-dev ec2-user >/dev/null && echo "accounting hierarchy ready"'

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
