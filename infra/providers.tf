locals {
  # Limite de permissions creee a la main (docs/deploiement-aws.md, etape 3) : tout role cree
  # par OpenTofu doit la porter, sinon le role d'apply n'a pas le droit de le creer. Elle
  # plafonne ce que ces roles peuvent faire, quelles que soient leurs politiques.
  permissions_boundary_arn = "arn:aws:iam::${var.tooling_account_id}:policy/apex-boundary"

  default_tags = {
    Project   = "apex"
    ManagedBy = "opentofu"
    Repo      = var.github_repository
  }
}

# Compte groupe-crit-tooling (330328490458) : tout Apex vit ici, sauf le DNS et le client
# Cognito (compte shared-services, voir plus bas).
# - en local : profil SSO (var.tooling_profile) ;
# - en CI    : identifiants deja poses par aws-actions/configure-aws-credentials (OIDC).
provider "aws" {
  region  = var.aws_region
  profile = var.tooling_profile

  # Garde-fou : refuse de travailler dans un autre compte que tooling.
  allowed_account_ids = [var.tooling_account_id]

  default_tags {
    tags = local.default_tags
  }
}

# Le certificat ACM de CloudFront et les fonctions Lambda@Edge doivent etre en us-east-1.
provider "aws" {
  alias   = "us_east_1"
  region  = "us-east-1"
  profile = var.tooling_profile

  allowed_account_ids = [var.tooling_account_id]

  default_tags {
    tags = local.default_tags
  }
}

# Compte groupe-crit-sharedservices (288081704369) : il possede la zone crit-atlas.com et le
# pool Cognito dev-crit-atlas (SSO CritAD). Meme montage que atlas-catalog/infra :
# - en local : profil SSO groupe-crit-sharedservices ;
# - en CI    : on endosse un role du compte shared-services (var.shared_services_role_arn),
#              cree a la main et limite aux enregistrements apex.crit-atlas.com et au pool.
provider "aws" {
  alias  = "shared_services"
  region = var.aws_region

  profile = var.shared_services_role_arn == null ? var.shared_services_profile : null

  dynamic "assume_role" {
    for_each = var.shared_services_role_arn == null ? [] : [1]
    content {
      role_arn     = var.shared_services_role_arn
      session_name = "apex-tofu"
    }
  }

  allowed_account_ids = [var.shared_services_account_id]

  default_tags {
    tags = local.default_tags
  }
}
