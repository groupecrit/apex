# Ressources d'Apex dans le compte groupe-crit-sharedservices (288081704369), sur le modele de
# atlas-catalog/infra : un client Cognito dans le pool partage dev-crit-atlas (SSO CritAD) et
# les enregistrements DNS apex.crit-atlas.com. Rien d'autre n'est cree ni modifie dans ce compte.

data "aws_route53_zone" "site" {
  provider     = aws.shared_services
  name         = var.route53_zone_name
  private_zone = false
}

data "aws_cognito_user_pool" "shared" {
  provider     = aws.shared_services
  user_pool_id = var.cognito_user_pool_id
}

locals {
  sso_callback_path = "/_apex/sso/callback"
  sso_signout_path  = "/_apex/sso/signout"
  sso_callback_url  = "https://${var.site_domain}${local.sso_callback_path}"
}

# Client dedie a Apex, sans secret : la Lambda@Edge utilise PKCE (comme le catalogue).
resource "aws_cognito_user_pool_client" "apex" {
  provider     = aws.shared_services
  name         = "apex-site"
  user_pool_id = data.aws_cognito_user_pool.shared.id

  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "email", "profile"]
  supported_identity_providers         = var.cognito_identity_providers

  callback_urls = [local.sso_callback_url]
  logout_urls   = ["https://${var.site_domain}/"]

  # Aucun flux d'authentification directe (SRP, mot de passe) : ce client ne delivre des jetons
  # que par le flux OAuth (code + PKCE) de la Hosted UI, donc via CritAD. Sinon, un compte
  # propre au pool pourrait obtenir un jeton Apex par InitiateAuth sans passer par le SSO.
  explicit_auth_flows = ["ALLOW_REFRESH_TOKEN_AUTH"]

  prevent_user_existence_errors = "ENABLED"

  id_token_validity      = var.sso_session_minutes
  access_token_validity  = 60
  refresh_token_validity = 1
  token_validity_units {
    id_token      = "minutes"
    access_token  = "minutes"
    refresh_token = "days"
  }
}

# --- Certificat (us-east-1, cree dans le compte tooling) valide par DNS dans la zone partagee ---

resource "aws_acm_certificate" "site" {
  provider          = aws.us_east_1
  domain_name       = var.site_domain
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  provider = aws.shared_services

  for_each = {
    for dvo in aws_acm_certificate.site.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      type   = dvo.resource_record_type
      record = dvo.resource_record_value
    }
  }

  zone_id = data.aws_route53_zone.site.zone_id
  name    = each.value.name
  type    = each.value.type
  records = [each.value.record]
  ttl     = 60
}

resource "aws_acm_certificate_validation" "site" {
  provider                = aws.us_east_1
  certificate_arn         = aws_acm_certificate.site.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}

# --- apex.crit-atlas.com -> CloudFront ---

resource "aws_route53_record" "site" {
  for_each = toset(["A", "AAAA"])
  provider = aws.shared_services

  zone_id = data.aws_route53_zone.site.zone_id
  name    = var.site_domain
  type    = each.value

  alias {
    name                   = aws_cloudfront_distribution.apex.domain_name
    zone_id                = aws_cloudfront_distribution.apex.hosted_zone_id
    evaluate_target_health = false
  }
}
