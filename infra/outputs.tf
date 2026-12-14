# Valeurs a reporter dans les variables GitHub du depot apex (docs/deploiement-aws.md, etape 6).

output "site_url" {
  value = "https://${var.site_domain}"
}

output "cloudfront_domain_name" {
  value = aws_cloudfront_distribution.apex.domain_name
}

output "instance_id" {
  value = aws_instance.apex.id
}

output "ecr_repository_url" {
  value = aws_ecr_repository.apex.repository_url
}

output "github_deploy_role_arn" {
  value = aws_iam_role.github_deploy.arn
}

output "ssm_deploy_document" {
  value = aws_ssm_document.deploy.name
}

output "data_volume_id" {
  value = aws_ebs_volume.data.id
}
