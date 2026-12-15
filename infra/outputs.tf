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

# A reporter dans les politiques des roles apex-tofu-plan et apex-tofu-apply apres le premier
# apply (docs/deploiement-aws.md, etape 7) : seuls ces identifiants peuvent etre modifies.
output "cloudfront_distribution_id" {
  value = aws_cloudfront_distribution.apex.id
}

output "cloudfront_oac_s3_id" {
  value = aws_cloudfront_origin_access_control.s3.id
}

output "cloudfront_oac_wake_id" {
  value = aws_cloudfront_origin_access_control.wake.id
}
