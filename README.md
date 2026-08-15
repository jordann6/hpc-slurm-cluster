# HPC Slurm Cluster

A Slurm cluster on AWS ParallelCluster with an EFA fabric queue, FSx for
Lustre backed by S3, and accounting with fair-share scheduling. Compute scales
from zero, so an idle cluster holds no compute capacity.

![Architecture](docs/architecture.png)

## Cost and teardown, up front

Three things bill continuously once the substrate is up, whether or not a job
is running:

| Resource | Rate |
|---|---|
| FSx Lustre, 1.2 TiB SCRATCH_2 | ~$0.20/hr |
| NAT gateway | ~$0.045/hr |
| RDS db.t4g.micro (accounting) | ~$0.016/hr |
| Head node, c6i.large | ~$0.085/hr |

That floor is about **$0.35/hour**. Compute is on top and only while jobs run:
c6i.large at $0.085/hr each, and the EFA queue at **$1.944/hr per
c5n.9xlarge**, which dominates everything else. A four-hour window with a
handful of short jobs and one two-node EFA run lands near **$5**.

Teardown has a strict order. The cluster owns compute instances and ENIs
inside the VPC that Terraform created, so destroying the VPC first strands
them and the destroy hangs on dependencies Terraform cannot see. `make destroy`
deletes the cluster, waits for it to actually go away, and only then runs
`terraform destroy`. Do not run `terraform destroy` on its own.

## Prerequisites

Two service quotas are zero or too low on a fresh account:

```
L-1216C47A   Running On-Demand Standard (A,C,D,H,I,M,R,T,Z) instances
             defaults to 32; two c5n.9xlarge alone need 72
L-F7808C92   Running On-Demand HPC instances
             defaults to 0; only needed if you switch to hpc7g
```

The cheap `compute` queue fits inside the default 32, so the cluster is usable
while the EFA raise is pending. Only act 4 needs the larger quota.

## Deploy

```bash
make venv        # ParallelCluster CLI
make test        # MPI correctness gate, terraform, policy gates
make deploy      # terraform substrate, then the cluster (~30 min total)
make seed        # upload input data and job sources to S3
```

Budget about 30 minutes. The substrate takes roughly 20 of them and the
cluster another 10. FSx dominates the substrate: the filesystem itself is a
few minutes, but **data repository associations are created one at a time per
filesystem**, so the second one does not start its clock until the first
finishes. The pair took 19 minutes on a first run, which is why both carry an
explicit 40 minute timeout rather than the provider default of 10.

`make seed` uploads the input grids, the stencil source, and the job scripts.
It only touches S3, so it can run before the cluster exists. Everything
reaches the filesystem through the data repository association rather than a
copy step.

Terraform owns the VPC, FSx, S3, IAM and the accounting database.
ParallelCluster owns only the cluster. Letting ParallelCluster create its own
VPC and filesystem would put them outside Terraform state, which is exactly
how an orphaned NAT gateway and a 1.2 TiB filesystem survive a teardown and
keep billing.

## Demo

```bash
make demo              # all six acts
./scripts/demo.sh 4    # or one at a time
```

| Act | What it proves |
|---|---|
| 1 | An idle cluster runs only the head node; both queues sit at zero |
| 2 | A queued job provisions real EC2 capacity, then gives it back |
| 3 | The Lustre data repository association makes S3 a POSIX directory |
| 4 | The same stencil over EFA versus ENA, compared on communication fraction |
| 5 | Accounting, fair-share between two accounts, and a QoS ceiling that refuses an oversized job |
| 6 | Idle compute is reclaimed automatically after 5 minutes |

### Measured result

From a full run in us-east-1, same binary, same 8192 grid, same 500
iterations, same four ranks:

| | ENA, c6i.large | EFA, c5n.9xlarge |
|---|---|---|
| Communication fraction | 17.5% | **0.8%** |
| Max communication seconds | 3.290 | **0.176** |
| Wall seconds | 18.768 | 21.023 |
| Checksum | 1.073498e+07 | 1.073498e+07 |

Time blocked on halo exchange fell by roughly 19x. Wall time went **up**,
because a c5n core is older and slower than a c6i core, and that is precisely
why the comparison is reported on communication fraction. The checksums match
bit for bit across both fabrics, so the two runs really are the same
computation.

## Five things worth explaining

### The MPI job is a real stencil, not a hello-world

`jobs/heat2d.c` solves the 2D heat equation by Jacobi iteration with a 1D row
decomposition. Every iteration, each rank trades boundary rows with its
neighbours before it can compute. That halo exchange is what makes
interconnect latency show up in wall clock time, which is the entire reason
the EFA comparison is meaningful. An `MPI_Bcast` benchmark would not touch it.

It uses `MPI_Sendrecv` rather than separate sends and receives. With blocking
sends in lockstep every rank posts its send simultaneously and the program
deadlocks the moment the message exceeds the eager threshold and the transport
stops buffering. That is a real bug this shape of code invites.

`tests/test_heat2d.sh` runs locally with no cluster and asserts the invariant
that matters: a domain-decomposed stencil must produce the **same checksum
regardless of rank count**. If the halo exchange is wrong, ranks compute
against stale boundary rows and the answer drifts with rank count while every
job still exits 0. Verified identical at 1, 2, 4, and 8 ranks.

### Read `comm_fraction`, not wall time

The job prints wall seconds, communication seconds, and the ratio. Wall time
varies with instance size and clock speed, so comparing it across two
different instance types proves nothing. The share of time spent blocked on
halo exchange is what the interconnect actually changes.

The EFA job refuses to run if `fi_info -p efa` finds no device. Without that
check libfabric quietly falls back to TCP and the run merely looks
disappointing rather than broken.

### EFA needs an odd security group and a placement group

The fabric bypasses the kernel network stack, and its traffic is not
expressible as ordinary port rules, so AWS requires a security group that
allows **all** traffic to and from itself. That is `aws_security_group.efa`,
and it looks alarming until you know why.

The cluster placement group matters just as much: without it MPI ranks can
land on hosts far enough apart in the datacenter that the latency swamps
whatever the fabric saves. And EFA does not work across availability zones at
all, which is why the whole cluster is single-AZ by design rather than by
simplification.

Not every EFA device is the same device. `FI_EFA_USE_DEVICE_RDMA=1` is common
advice and it **aborts the process** on c5n, whose first-generation EFA has no
rdma-read capability; only p4d and later support it. Left unset, libfabric
selects the best protocol the hardware actually has. The job script sets
`FI_PROVIDER=efa` and deliberately stops there.

### Recording usage is not the same as enforcing it

Slurm defaults `AccountingStorageEnforce` to `none`. Accounting still records
everything, `sacct` returns full history, and the fair-share tree renders with
correct-looking numbers, but **no limit is applied to anything**. A QoS ceiling
configured under that default is decoration: the oversized job runs.

The cluster template sets `associations,limits,qos`, which is what makes act 5
mean something.

Enforcement alone still is not a refusal. With limits on but no `DenyOnLimit`
flag, Slurm accepts a job that violates the ceiling and parks it `PENDING` on
`QOSMaxWallDurationPerJobLimit` indefinitely. That is worse than rejecting it,
because the submitter gets no error and waits on a job that can never start.
`setup-accounting.sh` sets the flag, so `sbatch` fails at submit time with the
reason attached.

### Nothing has a public IP or an open port 22

The head node lives in the private subnet and is reached over SSM. There is no
SSH key to manage, no bastion, and no port 22 exposed. Egress for package
installs goes out through the NAT gateway. VPC flow logs capture REJECT
traffic only, to S3 with a one-day lifecycle: an MPI cluster generates
millions of intra-cluster ACCEPT flows per job, and logging them to CloudWatch
would cost more than the compute.

## Layout

```
terraform/   VPC, FSx Lustre + S3 data repository associations, IAM, slurmdbd, flow logs
cluster/     ParallelCluster config template, rendered from Terraform outputs
jobs/        the MPI stencil and its sbatch scripts for both queues
scripts/     render-config, seed data, accounting setup, the six demo acts
tests/       MPI correctness gate, runs on a laptop with no cluster
```

## Teardown

```bash
make destroy
```

Deletes the cluster, waits for it to be gone, destroys the substrate, then
prints any surviving instance or filesystem tagged
`Project=hpc-slurm-cluster` so a clean teardown is verified rather than
assumed.
