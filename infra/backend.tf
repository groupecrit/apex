# Etat OpenTofu dans le compte tooling. Le bucket est cree A LA MAIN une seule fois (voir
# docs/deploiement-aws.md, etape 2) : il doit exister avant le premier "tofu init".
# Verrouillage natif S3 (use_lockfile) : pas de table DynamoDB a gerer.
# Les valeurs sont litterales : OpenTofu lit ce bloc avant de connaitre les variables.
terraform {
  backend "s3" {
    bucket       = "apex-tooling-tfstate-330328490458"
    key          = "apex/terraform.tfstate"
    region       = "eu-west-3"
    encrypt      = true
    use_lockfile = true
  }
}
