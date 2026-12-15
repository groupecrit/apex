# Snapshots quotidiens du volume de donnees (PostgreSQL), conserves var.snapshot_retention_days
# jours. Pris a 02:00 UTC, quand l'instance est en general arretee : le snapshot est alors
# parfaitement coherent. Restauration : docs/deploiement-aws.md, "Restaurer une sauvegarde".

resource "aws_iam_role" "dlm" {
  name                 = "apex-dlm"
  permissions_boundary = local.permissions_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "dlm.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "data" {
  description        = "Apex - snapshots quotidiens du volume de donnees"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { ApexBackup = "daily" }

    schedule {
      name      = "apex-daily"
      copy_tags = true

      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["02:00"]
      }

      retain_rule {
        count = var.snapshot_retention_days
      }

      tags_to_add = { SnapshotCreator = "apex-dlm" }
    }
  }
}
