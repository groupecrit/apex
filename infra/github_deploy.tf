# Role endosse par le workflow .github/workflows/deploy.yml (OIDC, sans cle AWS dans GitHub).
# Il peut : pousser une image dans le depot ECR apex, demarrer l'instance Apex et lancer
# le document SSM apex-deploy sur elle. Rien d'autre (pas de commande shell libre).
#
# Le fournisseur OIDC GitHub du compte est cree a la main (docs/deploiement-aws.md, etape 1).

data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

resource "aws_iam_role" "github_deploy" {
  name                 = "apex-github-deploy"
  permissions_boundary = local.permissions_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = data.aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:${var.github_repository}:environment:${var.github_deploy_environment}"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "github_deploy" {
  name = "apex-github-deploy"
  role = aws_iam_role.github_deploy.id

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
        Sid    = "EcrPushApex"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:BatchGetImage",
          "ecr:CompleteLayerUpload",
          "ecr:DescribeImages",
          "ecr:GetDownloadUrlForLayer",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart",
        ]
        Resource = aws_ecr_repository.apex.arn
      },
      {
        Sid      = "StartApexInstance"
        Effect   = "Allow"
        Action   = "ec2:StartInstances"
        Resource = aws_instance.apex.arn
      },
      {
        Sid      = "RunApexDeployDocumentOnApexInstance"
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = [aws_instance.apex.arn, aws_ssm_document.deploy.arn]
      },
      {
        # Ces lectures n'acceptent pas de restriction par ressource.
        Sid    = "ReadStatus"
        Effect = "Allow"
        Action = [
          "ec2:DescribeInstances",
          "ssm:DescribeInstanceInformation",
          "ssm:GetCommandInvocation",
          "ssm:ListCommandInvocations",
        ]
        Resource = "*"
      },
    ]
  })
}

# Seule commande que le deploiement peut lancer sur l'instance : apex-deploy <tag>, avec un tag
# verifie par une expression reguliere (pas d'injection de commande possible).
resource "aws_ssm_document" "deploy" {
  name            = "apex-deploy"
  document_type   = "Command"
  document_format = "JSON"

  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Deploie une version d'Apex (tag d'image ECR) sur l'instance."
    parameters = {
      tag = {
        type           = "String"
        description    = "Tag de l'image dans ECR (SHA du commit)."
        allowedPattern = "^[A-Za-z0-9._-]{1,128}$"
      }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "deploy"
      inputs = {
        timeoutSeconds = "900"
        runCommand     = ["/usr/local/bin/apex-deploy '{{ tag }}'"]
      }
    }]
  })
}
