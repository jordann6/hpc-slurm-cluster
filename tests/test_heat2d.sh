#!/usr/bin/env bash
#
# Correctness gate for the MPI stencil, runnable on a laptop with no cluster.
#
# The invariant: a domain-decomposed stencil must produce the same answer
# regardless of how many ranks it is decomposed across. If the halo exchange
# is wrong, ranks compute against stale or missing boundary rows and the
# checksum drifts with rank count. That is the single most common bug in this
# kind of code and it is invisible in a run that only checks the job exited 0.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$(mktemp -d)/heat2d"
trap 'rm -rf "$(dirname "${BIN}")"' EXIT

GRID="${GRID:-512}"
ITERS="${ITERS:-200}"

if ! command -v mpicc >/dev/null; then
	echo "SKIP: mpicc not found (brew install open-mpi)" >&2
	exit 0
fi

echo "=== building with warnings as errors ==="
mpicc -O3 -Wall -Wextra -Werror -o "${BIN}" "${REPO_ROOT}/jobs/heat2d.c" -lm

checksum_for() {
	mpirun --oversubscribe -np "$1" "${BIN}" "${GRID}" "${ITERS}" 2>/dev/null |
		awk -F= '/^checksum=/ {print $2}'
}

echo "=== checksum must not vary with rank count ==="
reference="$(checksum_for 1)"
if [[ -z "${reference}" ]]; then
	echo "FAIL: no checksum from the single-rank run" >&2
	exit 1
fi
echo "  1 rank:  ${reference}"

status=0
for ranks in 2 4 8; do
	if ((GRID % ranks != 0)); then
		continue
	fi
	got="$(checksum_for "${ranks}")"
	echo "  ${ranks} ranks: ${got}"
	if [[ "${got}" != "${reference}" ]]; then
		echo "FAIL: ${ranks} ranks gave ${got}, expected ${reference}" >&2
		echo "      the halo exchange is not preserving boundary values" >&2
		status=1
	fi
done

echo "=== uneven decomposition must be rejected, not silently wrong ==="
# 512 does not divide by 7. The program must abort rather than compute a
# partial grid and report a plausible-looking wrong answer.
if mpirun --oversubscribe -np 7 "${BIN}" 512 10 >/dev/null 2>&1; then
	echo "FAIL: 7 ranks against a 512 grid should have aborted" >&2
	status=1
else
	echo "  correctly refused"
fi

if ((status == 0)); then
	echo "PASS"
fi
exit "${status}"
