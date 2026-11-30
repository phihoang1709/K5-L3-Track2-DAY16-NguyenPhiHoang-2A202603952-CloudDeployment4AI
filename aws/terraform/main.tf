data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "zone-type"
    values = ["availability-zone"]
  }
}

locals {
  deploy        = var.deployment != null
}

resource "aws_vpc" "lab" {
  cidr_block           = "10.16.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = var.lab_name }
}

resource "aws_internet_gateway" "lab" {
  vpc_id = aws_vpc.lab.id
}

resource "aws_subnet" "public" {
  for_each = { a = 1, b = 2 }

  vpc_id            = aws_vpc.lab.id
  availability_zone = data.aws_availability_zones.available.names[each.value - 1]
  cidr_block        = cidrsubnet(aws_vpc.lab.cidr_block, 8, each.value)

  tags = { Name = "${var.lab_name}-public-${each.key}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.lab.id
  }
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "chatbot" {
  name        = "${var.lab_name}-chatbot"
  description = "Day 16 chatbot traffic"
  vpc_id      = aws_vpc.lab.id
}

resource "aws_vpc_security_group_ingress_rule" "student" {
  security_group_id = aws_security_group.chatbot.id
  cidr_ipv4         = var.student_cidr
  ip_protocol       = "tcp"
  from_port         = 8080
  to_port           = 8080
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.chatbot.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_ecr_repository" "chatbot" {
  name                 = var.lab_name
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true
}

# The CloudWatch log group /ecs/<lab> is created outside Terraform (ECS needs
# it to exist) and cannot be Terraform-managed here: the KodeKloud sandbox
# denies logs:PutRetentionPolicy and logs:DeleteLogGroup, so create/delete
# both fail. Cleanup deletes everything else; this empty log group stays.

resource "aws_ecs_cluster" "lab" {
  name = var.lab_name
}

resource "aws_iam_role" "execution" {
  name = "iam_role_${var.lab_name}-execution"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })
}

# KodeKloud sandbox denies iam:PutRolePolicy (inline role policies), so the
# execution role gets the same grants via AWS-managed policy attachments.
resource "aws_iam_role_policy_attachment" "image_and_logs" {
  role       = aws_iam_role.execution.id
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy_attachment" "runtime_key" {
  count = local.deploy ? 1 : 0

  role       = aws_iam_role.execution.id
  policy_arn = split(":", var.deployment.key_arn)[2] == "ssm" ? "arn:aws:iam::aws:policy/AmazonSSMReadOnlyAccess" : "arn:aws:iam::aws:policy/SecretsManagerReadWrite"
}

resource "aws_ecs_task_definition" "chatbot" {
  count = local.deploy ? 1 : 0

  family                   = var.lab_name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.execution.arn

  runtime_platform {
    cpu_architecture        = "X86_64"
    operating_system_family = "LINUX"
  }

  container_definitions = jsonencode([{
    name         = "chatbot"
    image        = "${aws_ecr_repository.chatbot.repository_url}@${var.deployment.image_digest}"
    essential    = true
    portMappings = [{ containerPort = 8080 }]
    environment = [
      { name = "APP_VERSION", value = var.deployment.release },
      { name = "LLM_PROVIDER", value = var.llm_provider },
      { name = "LLM_MODEL", value = var.llm_model },
    ]
    secrets = [{ name = "LLM_API_KEY", valueFrom = var.deployment.key_arn }]
    healthCheck = {
      command     = ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=2)"]
      interval    = 10
      timeout     = 5
      retries     = 3
      startPeriod = 20
    }
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = "/ecs/${var.lab_name}"
        awslogs-region        = var.region
        awslogs-stream-prefix = "ecs"
      }
    }
  }])

  lifecycle {
    create_before_destroy = true

    precondition {
      condition     = startswith(var.deployment.key_arn, "arn:${data.aws_partition.current.partition}:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter/") || startswith(var.deployment.key_arn, "arn:${data.aws_partition.current.partition}:secretsmanager:${var.region}:${data.aws_caller_identity.current.account_id}:secret:")
      error_message = "Use a key in the same AWS account and Region as the lab."
    }
  }
}

resource "aws_ecs_service" "chatbot" {
  count = local.deploy ? 1 : 0

  name                               = "chatbot"
  cluster                            = aws_ecs_cluster.lab.arn
  task_definition                    = aws_ecs_task_definition.chatbot[0].arn
  launch_type                        = "FARGATE"
  desired_count                      = 1
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  wait_for_steady_state              = true

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  network_configuration {
    subnets          = [for subnet in aws_subnet.public : subnet.id]
    security_groups  = [aws_security_group.chatbot.id]
    assign_public_ip = true
  }

  depends_on = [
    aws_iam_role_policy_attachment.image_and_logs,
    aws_iam_role_policy_attachment.runtime_key,
    aws_route_table_association.public,
    aws_vpc_security_group_ingress_rule.student,
    aws_vpc_security_group_egress_rule.https,
  ]
}
