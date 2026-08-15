# ParallelCluster config. Rendered from Terraform outputs by
# scripts/render-config.sh, so no subnet or filesystem id is ever copied by
# hand into this file.
#
# The split is deliberate: Terraform owns the durable substrate (VPC, FSx, S3,
# IAM, the accounting database) and ParallelCluster owns the cluster itself.
# Letting ParallelCluster create its own VPC and filesystem would put them
# outside Terraform state, which is exactly how orphaned NAT gateways and
# 1.2 TiB filesystems survive a teardown and keep billing.

Region: ${REGION}

Image:
  Os: alinux2023

HeadNode:
  InstanceType: c6i.large
  Networking:
    SubnetId: ${HEAD_SUBNET}
    AdditionalSecurityGroups:
      - ${SECURITY_GROUP}
  # No SSH key. Access is over SSM, so there is no key material to manage and
  # no port 22 open to the internet.
  Ssh:
    AllowedIps: 0.0.0.0/32
  LocalStorage:
    RootVolume:
      Size: 50
      Encrypted: true
  Iam:
    AdditionalIamPolicies:
      - Policy: ${S3_POLICY_ARN}
      - Policy: ${DBD_POLICY_ARN}
      - Policy: arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
  Imds:
    Secured: true

Scheduling:
  Scheduler: slurm

  SlurmSettings:
    # Nodes idle for 5 minutes are terminated. On a cluster where a single
    # EFA node costs $1.94/hr, the default 10 minutes is real money.
    ScaledownIdletime: 5

    # Accounting. Without this, sacct returns nothing and there is no
    # fair-share history to schedule against.
    Database:
      Uri: ${SLURMDBD_HOST}:3306
      UserName: slurmadmin
      PasswordSecretArn: ${SLURMDBD_SECRET}

    # Recording usage is not the same as acting on it. Slurm defaults
    # AccountingStorageEnforce to none, which leaves the QoS ceiling and the
    # fair-share weights as decoration: an oversized job is accepted and the
    # MaxWall limit never fires. This is what makes the limits real.
    CustomSlurmSettings:
      - AccountingStorageEnforce: associations,limits,qos

  SlurmQueues:
    # The cheap queue, where most of the demo runs. MPI here goes over
    # ordinary ENA networking, which is the honest baseline that makes the
    # EFA comparison mean something.
    - Name: compute
      CapacityType: ONDEMAND
      ComputeResources:
        - Name: standard
          Instances:
            - InstanceType: ${COMPUTE_INSTANCE}
          MinCount: 0
          MaxCount: ${COMPUTE_MAX}
          Efa:
            Enabled: false
      Networking:
        SubnetIds:
          - ${COMPUTE_SUBNET}
        AdditionalSecurityGroups:
          - ${SECURITY_GROUP}
        PlacementGroup:
          Enabled: true
          Name: ${PLACEMENT_GROUP}
      ComputeSettings:
        LocalStorage:
          RootVolume:
            Size: 50
            Encrypted: true
      Iam:
        AdditionalIamPolicies:
          - Policy: ${S3_POLICY_ARN}
          - Policy: arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore

    # The fabric queue. MinCount stays 0 so nothing in here bills until a job
    # actually asks for it.
    - Name: efa
      CapacityType: ONDEMAND
      ComputeResources:
        - Name: fabric
          Instances:
            - InstanceType: ${EFA_INSTANCE}
          MinCount: 0
          MaxCount: ${EFA_MAX_NODES}
          Efa:
            Enabled: true
            # GDRSupport is for GPU-direct RDMA and does not apply to a
            # CPU-only queue.
            GdrSupport: false
      Networking:
        SubnetIds:
          - ${COMPUTE_SUBNET}
        AdditionalSecurityGroups:
          - ${SECURITY_GROUP}
        PlacementGroup:
          Enabled: true
          Name: ${PLACEMENT_GROUP}
      ComputeSettings:
        LocalStorage:
          RootVolume:
            Size: 50
            Encrypted: true
      Iam:
        AdditionalIamPolicies:
          - Policy: ${S3_POLICY_ARN}
          - Policy: arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore

SharedStorage:
  # Attached by id rather than created here, so `pcluster delete-cluster`
  # cannot take the filesystem with it and Terraform stays the single owner.
  - Name: scratch
    StorageType: FsxLustre
    MountDir: /scratch
    FsxLustreSettings:
      FileSystemId: ${FSX_ID}

Monitoring:
  Logs:
    CloudWatch:
      Enabled: true
      RetentionInDays: 1
  Dashboards:
    CloudWatch:
      Enabled: false

Tags:
  - Key: Project
    Value: hpc-slurm-cluster
  - Key: Environment
    Value: dev
  - Key: Owner
    Value: jordan
  - Key: ManagedBy
    Value: parallelcluster
