#!/usr/bin/env bash
#
# Slurm accounting hierarchy. Run once on the head node after the cluster is up.
#
# Fair-share is the reason accounting exists. Without it the scheduler is
# first-come-first-served, so whoever submits the biggest array at 2am owns the
# cluster until it drains. With it, a user who has consumed more than their
# share drops in priority automatically.

set -euo pipefail

CLUSTER="${1:-hpc-slurm-dev}"

echo "=== creating accounts ==="
# Two accounts with deliberately unequal shares, so the effect is visible in a
# demo rather than theoretical.
sacctmgr -i add account research \
	Description="Research group" Organization=hpc Fairshare=70

sacctmgr -i add account ops \
	Description="Platform operations" Organization=hpc Fairshare=30

echo "=== associating users ==="
sacctmgr -i add user "$(whoami)" Account=research DefaultAccount=research
sacctmgr -i add user "$(whoami)" Account=ops

echo "=== setting a QoS ceiling ==="
# A single job cannot take the entire EFA queue. At $1.94/hr/node this is the
# guard between a typo and a surprising bill.
sacctmgr -i add qos capped \
	MaxTRESPerUser=cpu=144 \
	MaxWall=01:00:00 \
	Description="Ceiling on concurrent CPU and wall time"

sacctmgr -i modify cluster "$CLUSTER" set QOS=normal,capped

echo "=== current hierarchy ==="
sacctmgr show account withassoc format=Account,User,Fairshare,QOS
echo
sshare -a
