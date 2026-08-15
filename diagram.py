"""Render the architecture diagram.

    python3 diagram.py    ->  docs/architecture.png
"""

from diagrams import Cluster, Diagram, Edge
from diagrams.aws.compute import EC2
from diagrams.aws.database import RDS
from diagrams.aws.management import SystemsManager
from diagrams.aws.network import NATGateway, VPC
from diagrams.aws.storage import FsxForLustre, S3
from diagrams.onprem.compute import Server

GRAPH_ATTR = {
    "fontsize": "16",
    "bgcolor": "white",
    "pad": "0.6",
    "splines": "spline",
}

with Diagram(
    "HPC Slurm Cluster: scheduler, fabric, and parallel filesystem",
    filename="docs/architecture",
    show=False,
    direction="LR",
    graph_attr=GRAPH_ATTR,
):
    ssm = SystemsManager("SSM send-command\n(no SSH key, no port 22)")

    with Cluster("VPC, single AZ"):
        nat = NATGateway("NAT (egress only)")

        with Cluster("Private subnet"):
            head = Server("Head node\nslurmctld")

            with Cluster("compute queue (ENA)"):
                cpu = EC2("c6i.large x0-4")

            with Cluster("efa queue (EFA fabric)"):
                efa = EC2("c5n.9xlarge x0-2")

        lustre = FsxForLustre("FSx Lustre\nSCRATCH_2 1.2 TiB")
        acct = RDS("slurmdbd\naccounting")

    bucket = S3("S3 data bucket")
    vpc_note = VPC("cluster placement group")

    # Control path.
    ssm >> Edge(label="operator access") >> head
    head >> Edge(label="power-save plugin\nscales 0 to N") >> cpu
    head >> Edge(label="power-save plugin") >> efa
    head >> Edge(style="dashed", label="sacct / fair-share") >> acct

    # Storage path. The DRA is the interesting edge: metadata imports, then
    # contents stream on first read, and results export back automatically.
    bucket >> Edge(style="dashed", label="DRA: import metadata") >> lustre
    lustre >> Edge(style="dashed", label="auto-export results") >> bucket
    cpu >> Edge(label="/scratch") >> lustre
    efa >> Edge(label="/scratch") >> lustre

    # Fabric. Ranks on the EFA queue bypass the kernel network stack.
    # Leading blank lines push the self-loop label clear of the cluster title,
    # which graphviz otherwise draws on top of it.
    efa >> Edge(color="firebrick", label="\n\n\nhalo exchange\nover libfabric") >> efa
    vpc_note >> Edge(style="dotted", label="low-latency placement") >> efa

    cpu >> Edge(style="dotted") >> nat
    efa >> Edge(style="dotted") >> nat
