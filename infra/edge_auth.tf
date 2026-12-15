# Lambda@Edge (viewer-request) : SSO CRIT obligatoire devant tout Apex. Doit etre en us-east-1
# et ne peut pas lire de variables d'environnement : sa configuration est integree au code.

# Cles publiques du pool Cognito, integrees au code (la fonction les recharge seule si Cognito
# en ajoute une). Ressource publique, lisible sans identifiants.
data "http" "cognito_jwks" {
  url = "https://cognito-idp.${var.aws_region}.amazonaws.com/${var.cognito_user_pool_id}/.well-known/jwks.json"

  lifecycle {
    postcondition {
      condition     = self.status_code == 200
      error_message = "Impossible de lire les cles publiques du pool Cognito."
    }
  }
}

locals {
  edge_config = {
    region            = var.aws_region
    userPoolId        = var.cognito_user_pool_id
    clientId          = aws_cognito_user_pool_client.apex.id
    cognitoDomain     = var.cognito_domain
    siteDomain        = var.site_domain
    callbackPath      = local.sso_callback_path
    signoutPath       = local.sso_signout_path
    callbackUrl       = local.sso_callback_url
    idTokenTtlSeconds = var.sso_session_minutes * 60
    identityProviders = var.cognito_identity_providers
  }

  edge_auth_source = templatefile("${path.module}/lambda/edge-auth/index.js.tftpl", {
    config_json = jsonencode(local.edge_config)
    jwks_json   = jsonencode(jsondecode(data.http.cognito_jwks.response_body))
  })
}

data "archive_file" "edge_auth" {
  type        = "zip"
  output_path = "${path.module}/.build/edge-auth.zip"

  source {
    content  = local.edge_auth_source
    filename = "index.js"
  }
}

resource "aws_iam_role" "edge_auth" {
  provider             = aws.us_east_1
  name                 = "apex-edge-auth"
  permissions_boundary = local.permissions_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = ["lambda.amazonaws.com", "edgelambda.amazonaws.com"] }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "edge_auth_logs" {
  provider   = aws.us_east_1
  role       = aws_iam_role.edge_auth.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_lambda_function" "edge_auth" {
  provider = aws.us_east_1

  function_name = "apex-edge-auth"
  role          = aws_iam_role.edge_auth.arn
  handler       = "index.handler"
  runtime       = "nodejs22.x"
  filename      = data.archive_file.edge_auth.output_path
  # Empreinte du code lui-meme (pas du zip, dont les dates internes varient selon la machine) :
  # un plan sans changement de code ne montre jamais de modification de la fonction.
  source_code_hash = base64sha256(local.edge_auth_source)
  timeout          = 5
  memory_size      = 128

  # Lambda@Edge exige une version publiee : CloudFront reference l'ARN qualifie.
  publish = true
}
