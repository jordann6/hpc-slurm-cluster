#!/usr/bin/env bash
#
# Render cluster/cluster-config.yaml from Terraform outputs.
#
# Every id in the ParallelCluster config comes from state rather than from a
# human reading console output, which is the usual source of a cluster that
# comes up in the wrong subnet or silently without the shared filesystem.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TPL="${REPO_ROOT}/cluster/cluster-config.yaml.tpl"
OUT="${REPO_ROOT}/cluster/cluster-config.yaml"

cd "${REPO_ROOT}"

if ! terraform -chdir=terraform output -json pcluster_config_values >/dev/null 2>&1; then
	echo "no terraform outputs found; run 'make substrate' first" >&2
	exit 1
fi

eval "$(terraform -chdir=terraform output -json pcluster_config_values | python3 -c '
import json, shlex, sys

values = json.load(sys.stdin)
mapping = {
    "REGION": "region",
    "HEAD_SUBNET": "head_subnet",
    "COMPUTE_SUBNET": "compute_subnet",
    "SECURITY_GROUP": "security_group",
    "PLACEMENT_GROUP": "placement_group",
    "FSX_ID": "fsx_id",
    "S3_POLICY_ARN": "s3_policy_arn",
    "DBD_POLICY_ARN": "dbd_policy_arn",
    "SLURMDBD_HOST": "slurmdbd_host",
    "SLURMDBD_SECRET": "slurmdbd_secret",
    "EFA_INSTANCE": "efa_instance",
    "COMPUTE_INSTANCE": "compute_instance",
    "EFA_MAX_NODES": "efa_max_nodes",
    "COMPUTE_MAX": "compute_max",
    "DATA_BUCKET": "data_bucket",
}

missing = [k for k, v in mapping.items() if values.get(v) in (None, "")]
if missing:
    sys.exit(f"terraform output is missing values for: {\", \".join(missing)}")

for env_name, key in mapping.items():
    print(f"export {env_name}={shlex.quote(str(values[key]))}")
')"

# envsubst only substitutes the names listed, so a stray shell-looking string
# in the template is left alone rather than silently blanked.
# Literal on purpose: envsubst takes the names to substitute as text, so
# expanding them here would pass their values instead of their names.
# shellcheck disable=SC2016
VARS='${REGION} ${HEAD_SUBNET} ${COMPUTE_SUBNET} ${SECURITY_GROUP} ${PLACEMENT_GROUP} ${FSX_ID} ${S3_POLICY_ARN} ${DBD_POLICY_ARN} ${SLURMDBD_HOST} ${SLURMDBD_SECRET} ${EFA_INSTANCE} ${COMPUTE_INSTANCE} ${EFA_MAX_NODES} ${COMPUTE_MAX}'

envsubst "${VARS}" <"${TPL}" >"${OUT}"

# A leftover placeholder means the template gained a variable the mapping does
# not know about, which would otherwise reach pcluster as a literal.
# shellcheck disable=SC2016  # searching for a literal ${ in the output
if grep -q '\${' "${OUT}"; then
	echo "unsubstituted placeholders remain in ${OUT}:" >&2
	# shellcheck disable=SC2016
	grep -n '\${' "${OUT}" >&2
	exit 1
fi

echo "wrote ${OUT}"
