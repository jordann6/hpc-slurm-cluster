#!/bin/bash
#SBATCH --job-name=heat2d-efa
#SBATCH --partition=efa
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=2
#SBATCH --time=00:15:00
#SBATCH --output=/scratch/results/heat2d-efa-%j.out
#SBATCH --account=research

# Same binary, same grid, same iteration count, over the EFA fabric.
#
# The comparison only means something if the rank layout matches the baseline
# exactly, which is why ntasks-per-node is pinned rather than left to fill the
# much larger c5n.9xlarge.

set -euo pipefail

module load openmpi

cd /scratch
mkdir -p results

echo "=== node allocation ==="
scontrol show hostnames "$SLURM_JOB_NODELIST"

echo "=== fabric check ==="
# If this lists no EFA device, the job is silently running over TCP and the
# comparison is meaningless. Fail loudly instead.
if ! fi_info -p efa >/dev/null 2>&1; then
	echo "ERROR: no EFA provider found; this would fall back to TCP" >&2
	exit 1
fi
fi_info -p efa | head -20

# Force libfabric to use the EFA provider rather than letting it pick. Without
# this, a misconfigured node quietly falls back to sockets and the run just
# looks disappointing rather than broken.
export FI_PROVIDER=efa

# FI_EFA_USE_DEVICE_RDMA is deliberately NOT set. c5n.9xlarge carries
# first-generation EFA, which has no rdma-read capability, and libfabric
# aborts the process outright when the variable is set on hardware that
# cannot honor it. Only p4d and later support it. Left unset, libfabric
# selects the best protocol the device actually has.

srun --mpi=pmix ./heat2d "${GRID:-8192}" "${ITERS:-500}"
