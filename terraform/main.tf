locals {
  name = "devops-task-${var.environment}"
}

# ---- Network: the default VPC ----
data "aws_vpc" "default" {
  default = true
}

# Not every availability zone offers every instance type.
data "aws_ec2_instance_type_offerings" "supported" {
  location_type = "availability-zone"

  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }

  filter {
    name   = "default-for-az"
    values = ["true"]
  }

  filter {
    name   = "availability-zone"
    values = data.aws_ec2_instance_type_offerings.supported.locations
  }
}

# Only HTTP comes in. There is no SSH rule: access is through SSM.
resource "aws_security_group" "app" {
  name        = "${local.name}-sg"
  description = "HTTP in, HTTPS out"
  vpc_id      = data.aws_vpc.default.id
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  for_each = toset(var.allowed_http_cidrs)

  security_group_id = aws_security_group.app.id
  cidr_ipv4         = each.value
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

# HTTPS out covers package repositories, GHCR, SSM and CloudWatch.
resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.app.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

# ---- Logs ----
resource "aws_cloudwatch_log_group" "app" {
  name              = "/devops-task/${var.environment}"
  retention_in_days = var.log_retention_days
}

# ---- Server ----
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_instance" "app" {
  ami                         = data.aws_ssm_parameter.al2023.value
  instance_type               = var.instance_type
  subnet_id                   = sort(data.aws_subnets.default.ids)[0]
  vpc_security_group_ids      = [aws_security_group.app.id]
  iam_instance_profile        = aws_iam_instance_profile.app.name
  associate_public_ip_address = true

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    deploy_script = base64encode(file("${path.module}/../scripts/deploy.sh"))
    app_env       = var.environment
    app_image     = var.app_image
    log_group     = aws_cloudwatch_log_group.app.name
    region        = var.region
  })
  user_data_replace_on_change = true

  # IMDSv2 only. A hop limit of 1 keeps containers away from the role credentials.
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    encrypted   = true
  }

  tags = {
    Name = local.name
  }

  # A newer AMI release must not silently replace a running server.
  lifecycle {
    ignore_changes = [ami]
  }

  # Permissions and network rules must exist before the first boot script runs.
  depends_on = [
    aws_iam_role_policy.instance,
    aws_vpc_security_group_egress_rule.https,
  ]
}
