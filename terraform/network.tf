locals {
  name = "${var.cluster_name}-${var.environment}"
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = { Name = local.name }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = local.name }
}

# Holds the NAT gateway and nothing else. Instances never launch here, so
# auto-assigning public IPs would only create a way to get one by accident.
resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.this.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, 0)
  availability_zone       = var.compute_az
  map_public_ip_on_launch = false

  tags = { Name = "${local.name}-public" }
}

# Head node, compute nodes and FSx all live here, privately. Access to the head
# node is over SSM, so nothing in this cluster needs a public IP or an open
# port 22, and egress for package installs goes out through the NAT gateway.
#
# Single AZ on purpose: EFA does not work across availability zones, and
# cross-AZ MPI pays both the latency and the data transfer charge.
resource "aws_subnet" "compute" {
  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 1)
  availability_zone = var.compute_az

  tags = { Name = "${local.name}-compute" }
}

# Terraform does not create the default security group, but it does adopt it.
# Declaring it with no rules replaces the permissive default that every VPC
# ships with, which is otherwise an open lateral path nobody chose.
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  # No ingress and no egress blocks: both end up empty.
}

resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = local.name }
}

resource "aws_nat_gateway" "this" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id
  tags          = { Name = local.name }

  depends_on = [aws_internet_gateway.this]
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }

  tags = { Name = "${local.name}-public" }
}

resource "aws_route_table" "compute" {
  vpc_id = aws_vpc.this.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this.id
  }

  tags = { Name = "${local.name}-compute" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "compute" {
  subnet_id      = aws_subnet.compute.id
  route_table_id = aws_route_table.compute.id
}

# EFA requires a security group that allows ALL traffic to and from itself.
# This is not laziness: the fabric bypasses the kernel network stack and its
# traffic is not expressible as ordinary port rules. AWS documents this
# self-referencing all-traffic rule as the requirement.
resource "aws_security_group" "efa" {
  name        = "${local.name}-efa"
  description = "EFA fabric traffic between cluster nodes"
  vpc_id      = aws_vpc.this.id

  tags = { Name = "${local.name}-efa" }
}

resource "aws_vpc_security_group_ingress_rule" "efa_self" {
  security_group_id            = aws_security_group.efa.id
  referenced_security_group_id = aws_security_group.efa.id
  ip_protocol                  = "-1"
  description                  = "EFA requires unrestricted self-referencing traffic"
}

resource "aws_vpc_security_group_egress_rule" "efa_self" {
  security_group_id            = aws_security_group.efa.id
  referenced_security_group_id = aws_security_group.efa.id
  ip_protocol                  = "-1"
  description                  = "EFA requires unrestricted self-referencing traffic"
}

# Package installs and S3 access on first boot go out through the NAT gateway.
resource "aws_vpc_security_group_egress_rule" "efa_internet" {
  security_group_id = aws_security_group.efa.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
  description       = "Outbound for package installs and S3"
}

# Placement group. Without it, MPI ranks can land on hosts far enough apart in
# the datacenter that the latency swamps whatever the fabric saves.
resource "aws_placement_group" "compute" {
  name     = local.name
  strategy = "cluster"
}
