# Instance unique : Docker (Caddy + app Next.js + PostgreSQL), arretee apres
# var.idle_minutes minutes sans requete, redemarree par la page de reveil (wake.tf).

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_iam_role" "instance" {
  name                 = "apex-instance"
  permissions_boundary = local.permissions_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Session Manager et Run Command (deploiement), sans SSH.
resource "aws_iam_role_policy_attachment" "instance_ssm" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "instance" {
  name = "apex-instance"
  role = aws_iam_role.instance.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid    = "EcrPullApexOnly"
        Effect = "Allow"
        Action = [
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchCheckLayerAvailability",
        ]
        Resource = aws_ecr_repository.apex.arn
      },
      {
        # Fichiers de deploiement publies par l'apply (host_config.tf) : lecture seule.
        Sid      = "ReadHostConfig"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:ListBucket"]
        Resource = [aws_s3_bucket.host_config.arn, "${aws_s3_bucket.host_config.arn}/*"]
      },
      {
        # Secrets d'Apex uniquement (/apex/*). Ils sont chiffres avec la cle geree par AWS
        # aws/ssm, utilisable via SSM sans droit KMS supplementaire.
        Sid    = "ReadApexSecrets"
        Effect = "Allow"
        Action = ["ssm:GetParametersByPath", "ssm:GetParameters", "ssm:GetParameter"]
        Resource = [
          "arn:aws:ssm:${var.aws_region}:${var.tooling_account_id}:parameter${local.ssm_prefix}",
          "arn:aws:ssm:${var.aws_region}:${var.tooling_account_id}:parameter${local.ssm_prefix}/*",
        ]
      },
      {
        Sid      = "DecryptApexSecretsViaSsm"
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = "*"
        Condition = {
          StringEquals = { "kms:ViaService" = "ssm.${var.aws_region}.amazonaws.com" }
        }
      },
    ]
  })
}

resource "aws_iam_instance_profile" "instance" {
  name = "apex-instance"
  role = aws_iam_role.instance.name
}

locals {
  ssm_prefix = "/apex"
}

resource "aws_instance" "apex" {
  ami                    = data.aws_ssm_parameter.al2023.insecure_value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  availability_zone      = var.availability_zone
  vpc_security_group_ids = [aws_security_group.instance.id]
  iam_instance_profile   = aws_iam_instance_profile.instance.name

  # "shutdown" depuis l'instance (arret pour inactivite) = ARRET, jamais suppression.
  instance_initiated_shutdown_behavior = "stop"
  disable_api_termination              = true

  metadata_options {
    http_tokens                 = "required" # IMDSv2 uniquement
    http_put_response_hop_limit = 1          # les conteneurs n'atteignent pas les identifiants de l'instance
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true
    tags                  = { Name = "apex-root", Project = "apex" }
  }

  user_data = templatefile("${path.module}/templates/user-data.sh.tftpl", {
    aws_region             = var.aws_region
    ecr_repository_url     = aws_ecr_repository.apex.repository_url
    ssm_prefix             = local.ssm_prefix
    public_url             = "https://${var.site_domain}"
    idle_minutes           = var.idle_minutes
    data_volume_id         = aws_ebs_volume.data.id
    host_config_bucket     = aws_s3_bucket.host_config.id
    docker_compose_version = var.docker_compose_version
    apex_deploy_script     = file("${path.module}/../deploy/host/apex-deploy.sh")
  })

  tags = { Name = "apex" }

  lifecycle {
    # - ami : une nouvelle AMI Amazon Linux ne doit pas remplacer l'instance a l'improviste ;
    # - user_data : il ne s'execute qu'au premier demarrage. Pour appliquer un changement,
    #   remplacer l'instance volontairement (docs/deploiement-aws.md, "Remplacer l'instance") :
    #   les donnees sont sur le volume aws_ebs_volume.data, qui est conserve.
    ignore_changes = [ami, user_data]
  }
}

# Volume de donnees PostgreSQL, separe du volume systeme : il survit au remplacement de
# l'instance et c'est lui qui est sauvegarde chaque jour (backup.tf).
resource "aws_ebs_volume" "data" {
  availability_zone = var.availability_zone
  size              = var.data_volume_gb
  type              = "gp3"
  encrypted         = true

  tags = {
    Name       = "apex-data"
    ApexBackup = "daily"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_volume_attachment" "data" {
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data.id
  instance_id = aws_instance.apex.id
}

# IP fixe : origine stable pour CloudFront malgre les arrets et redemarrages.
resource "aws_eip" "apex" {
  domain   = "vpc"
  instance = aws_instance.apex.id

  tags = { Name = "apex" }

  depends_on = [aws_internet_gateway.apex]
}
