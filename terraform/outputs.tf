output "instance_id" {
  description = "GitHub variable EC2_INSTANCE_ID"
  value       = aws_instance.app.id
}

output "deploy_role_arn" {
  description = "GitHub variable AWS_DEPLOY_ROLE_ARN"
  value       = aws_iam_role.deploy.arn
}

output "app_url" {
  value = "http://${aws_instance.app.public_ip}"
}

output "log_group" {
  value = aws_cloudwatch_log_group.app.name
}
