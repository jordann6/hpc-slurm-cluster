#!/usr/bin/env bash
#
# Slurm accounting hierarchy. Run once on the head node after the cluster is up.
#
# Fair-share is the reason accounting exists. Without it the scheduler is
# first-come-first-served, so whoever submits the biggest array at 2am owns the
# cluster until it drains. With it, a user who has consumed more than their
# share drops in priority automatically.

set -euo pipefail

# sudo resets PATH to secure_path, which omits the Slurm binaries, so this
# has to be set here rather than relying on the caller's login shell.
export PATH="/opt/slurm/bin:/opt/slurm/sbin:${PATH}"

CLUSTER="${1:-hpc-slurm-dev}"

# sacctmgr needs Slurm admin rights, so this runs as root, which means the
# account owner cannot be inferred from whoami. Jobs are submitted by ec2-user.
SLURM_USER="${2:-ec2-user}"

# Every add below is guarded. sacctmgr exits non-zero when an entity already
# exists, and under set -e that turns a second run into a failure rather than
# a no-op.
echo "=== creating accounts ==="
# Two accounts with deliberately unequal shares, so the effect is visible in a
# demo rather than theoretical.
sacctmgr -i add account research \
	Description="Research group" Organization=hpc Fairshare=70 || true

sacctmgr -i add account ops \
	Description="Platform operations" Organization=hpc Fairshare=30 || true

echo "=== associating users ==="
sacctmgr -i add user "$SLURM_USER" Account=research DefaultAccount=research || true
sacctmgr -i add user "$SLURM_USER" Account=ops || true

echo "=== setting a QoS ceiling ==="
# A single job cannot take the entire EFA queue. At $1.94/hr/node this is the
# guard between a typo and a surprising bill.
sacctmgr -i add qos capped \
	MaxTRESPerUser=cpu=144 \
	MaxWall=01:00:00 \
	Description="Ceiling on concurrent CPU and wall time" || true

# DenyOnLimit is what makes the ceiling a refusal. Without it Slurm accepts an
# oversized job and parks it PENDING on QOSMaxWallDurationPerJobLimit forever,
# which is worse than rejecting it: the submitter gets no error and waits on a
# job that can never start. The modify also repairs a QoS from an earlier run.
sacctmgr -i modify qos capped set \
	MaxTRESPerUser=cpu=144 \
	MaxWall=01:00:00 \
	Flags=DenyOnLimit

sacctmgr -i modify cluster "$CLUSTER" set QOS=normal,capped

echo "=== current hierarchy ==="
sacctmgr show account withassoc format=Account,User,Fairshare,QOS
echo
sshare -a
