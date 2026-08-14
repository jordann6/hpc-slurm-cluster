#!/bin/bash
#SBATCH --job-name=heat2d-ena
#SBATCH --partition=compute
#SBATCH --nodes=2
#SBATCH --ntasks-per-node=2
#SBATCH --time=00:15:00
#SBATCH --output=/scratch/results/heat2d-ena-%j.out
#SBATCH --account=research

# Baseline run: the same binary over ordinary ENA networking. This is the
# honest comparison point for the EFA run, and running it first means the EFA
# numbers are measured against something rather than asserted.

set -euo pipefail

module load openmpi

cd /scratch
mkdir -p results

echo "=== node allocation ==="
scontrol show hostnames "$SLURM_JOB_NODELIST"
echo "interconnect: ENA (no EFA on this queue)"

srun --mpi=pmix ./heat2d "${GRID:-8192}" "${ITERS:-500}"
