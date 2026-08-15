#!/usr/bin/env bash
#
# Seed the S3 bucket behind the Lustre data repository association, then show
# that the files appear in the filesystem without anyone copying them.
#
# This is the part of FSx for Lustre worth demonstrating: the DRA imports
# metadata only, so files are visible and stat-able immediately and their
# contents stream in on first read. A 400GB dataset is browsable in seconds.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

BUCKET="$(terraform -chdir=terraform output -raw data_bucket)"
# pcluster_config_values is an object, so it needs -json. With -raw terraform
# errors out and the fallback below silently pins the region regardless of what
# the configuration actually says.
REGION="$(terraform -chdir=terraform output -json pcluster_config_values | python3 -c 'import json,sys; print(json.load(sys.stdin)["region"])' 2>/dev/null || echo us-east-1)"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

echo "=== generating input files ==="
for i in $(seq 1 20); do
	# Deterministic content so the checksum comparison after export is
	# meaningful rather than comparing random noise.
	python3 -c "
import sys
seed = ${i}
with open('${WORK}/grid-${i}.dat', 'w') as f:
    for row in range(2000):
        f.write(' '.join(str((seed * row + col) % 97) for col in range(200)))
        f.write('\n')
"
done

du -sh "${WORK}"

echo "=== uploading to s3://${BUCKET}/input/ ==="
aws s3 sync "${WORK}" "s3://${BUCKET}/input/" --region "${REGION}" --only-show-errors

# The stencil source and its job scripts ride the same data repository
# association, so they land on the filesystem the same way the data does and
# the demo has no separate copy step to forget.
echo "=== uploading job sources to s3://${BUCKET}/input/src/ ==="
aws s3 sync jobs "s3://${BUCKET}/input/src/" --region "${REGION}" --only-show-errors
aws s3 cp scripts/setup-accounting.sh "s3://${BUCKET}/input/src/" \
	--region "${REGION}" --only-show-errors

echo
echo "Now on the head node:"
echo "  ls -la /scratch/input/     # visible immediately, no copy took place"
echo "  head -c 100 /scratch/input/grid-1.dat   # contents stream in on first read"
echo
echo "Results written to /scratch/results/ auto-export back to"
echo "  s3://${BUCKET}/results/"
