# Fichiers de deploiement de l'instance (dossier deploy/ du depot : compose, Caddyfile,
# install.sh, arret pour inactivite, unites systemd). Ils s'executent en root sur l'hote.
#
# Ils sont publies ici par l'apply OpenTofu, et l'instance les relit a chaque deploiement et a
# chaque demarrage. Ils ne sont PAS livres dans l'image Docker : le role de deploiement, qui
# peut pousser n'importe quelle image dans ECR, n'a aucun droit sur ce bucket et ne peut donc
# ni remplacer ces scripts ni demander de montage de l'hote.
# Une modification de deploy/ s'applique donc en deux temps : apply OpenTofu, puis
# deploiement (ou redemarrage de l'instance).

locals {
  # deploy/host/ contient apex-deploy, installe une fois par le user-data : pas publie ici.
  host_config_files = toset([
    for f in fileset("${path.module}/../deploy", "**") : f if !startswith(f, "host/")
  ])
}

resource "aws_s3_bucket" "host_config" {
  bucket = "apex-host-config-${var.tooling_account_id}"
}

resource "aws_s3_bucket_public_access_block" "host_config" {
  bucket                  = aws_s3_bucket.host_config.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "host_config" {
  bucket = aws_s3_bucket.host_config.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_versioning" "host_config" {
  bucket = aws_s3_bucket.host_config.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "host_config" {
  bucket = aws_s3_bucket.host_config.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_object" "host_config" {
  for_each = local.host_config_files

  bucket = aws_s3_bucket.host_config.id
  key    = "deploy/${each.value}"
  source = "${path.module}/../deploy/${each.value}"
  etag   = filemd5("${path.module}/../deploy/${each.value}")
}
