# Secret partage entre CloudFront (en-tete X-Origin-Verify ajoute a chaque requete vers
# l'origine) et Caddy sur l'instance (qui refuse toute requete sans lui). Genere ici parce que
# CloudFront doit le connaitre : il se trouve donc dans l'etat OpenTofu (bucket S3 chiffre,
# acces limite). Les AUTRES secrets d'Apex (NEXTAUTH_SECRET, JIRA_ENCRYPTION_KEY,
# POSTGRES_PASSWORD, ANTHROPIC_API_KEY) sont crees a la main dans SSM et ne passent jamais
# par OpenTofu (docs/deploiement-aws.md, etape 4).
resource "random_id" "origin_verify" {
  byte_length = 32
}

resource "aws_ssm_parameter" "origin_verify" {
  name        = "${local.ssm_prefix}/ORIGIN_VERIFY_SECRET"
  description = "Apex : en-tete secret CloudFront -> instance (gere par OpenTofu)"
  type        = "SecureString"
  value       = random_id.origin_verify.hex
}
