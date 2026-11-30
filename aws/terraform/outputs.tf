output "repository_url" {
  value = aws_ecr_repository.chatbot.repository_url
}

output "ecs_cluster" {
  value = aws_ecs_cluster.lab.name
}

output "task_definition" {
  value = try(aws_ecs_task_definition.chatbot[0].arn, null)
}

output "log_group" {
  value = "/ecs/${var.lab_name}"
}
