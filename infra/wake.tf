# Reveil de l'instance : quand elle est arretee, CloudFront n'arrive pas a la joindre (502/504)
# et sert a la place la page /_apex/wake.html (bucket S3 ci-dessous). Cette page appelle
# /_apex/wake (fonction Lambda ci-dessous, derriere CloudFront et donc derriere le SSO), qui
# demarre l'instance, puis recharge Apex des que /api/health repond (environ 2 minutes).

# --- Page "Apex demarre..." ---------------------------------------------------------------

resource "aws_s3_bucket" "static" {
  bucket = "apex-static-${var.tooling_account_id}"
}

resource "aws_s3_bucket_public_access_block" "static" {
  bucket                  = aws_s3_bucket.static.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "static" {
  bucket = aws_s3_bucket.static.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "static" {
  bucket = aws_s3_bucket.static.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_object" "wake_page" {
  bucket        = aws_s3_bucket.static.id
  key           = "_apex/wake.html"
  content       = file("${path.module}/static/wake.html")
  content_type  = "text/html; charset=utf-8"
  cache_control = "no-store"
  etag          = filemd5("${path.module}/static/wake.html")
}

# Lecture du bucket par la distribution Apex uniquement.
resource "aws_s3_bucket_policy" "static" {
  bucket = aws_s3_bucket.static.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "CloudFrontApexOnly"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.static.arn}/*"
      Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.apex.arn } }
    }]
  })
}

# --- Fonction de reveil -------------------------------------------------------------------

data "archive_file" "wake" {
  type        = "zip"
  output_path = "${path.module}/.build/wake.zip"

  source {
    content  = file("${path.module}/lambda/wake/index.mjs")
    filename = "index.mjs"
  }
}

resource "aws_iam_role" "wake" {
  name                 = "apex-wake"
  permissions_boundary = local.permissions_boundary_arn

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "wake_logs" {
  role       = aws_iam_role.wake.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "wake" {
  name = "apex-wake"
  role = aws_iam_role.wake.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "StartApexInstanceOnly"
        Effect   = "Allow"
        Action   = "ec2:StartInstances"
        Resource = aws_instance.apex.arn
      },
      {
        # DescribeInstances n'accepte pas de restriction par ressource.
        Sid      = "ReadInstanceState"
        Effect   = "Allow"
        Action   = "ec2:DescribeInstances"
        Resource = "*"
      },
    ]
  })
}

resource "aws_cloudwatch_log_group" "wake" {
  name              = "/aws/lambda/apex-wake"
  retention_in_days = 30
}

resource "aws_lambda_function" "wake" {
  function_name    = "apex-wake"
  role             = aws_iam_role.wake.arn
  handler          = "index.handler"
  runtime          = "nodejs22.x"
  filename         = data.archive_file.wake.output_path
  source_code_hash = base64sha256(file("${path.module}/lambda/wake/index.mjs"))
  timeout          = 10
  memory_size      = 128

  environment {
    variables = { INSTANCE_ID = aws_instance.apex.id }
  }

  depends_on = [aws_cloudwatch_log_group.wake]
}

# URL de fonction joignable uniquement par la distribution Apex (signature OAC).
resource "aws_lambda_function_url" "wake" {
  function_name      = aws_lambda_function.wake.function_name
  authorization_type = "AWS_IAM"
}

resource "aws_lambda_permission" "wake_url_from_cloudfront" {
  statement_id  = "CloudFrontApexInvokeUrl"
  action        = "lambda:InvokeFunctionUrl"
  function_name = aws_lambda_function.wake.function_name
  principal     = "cloudfront.amazonaws.com"
  source_arn    = aws_cloudfront_distribution.apex.arn
}

resource "aws_lambda_permission" "wake_from_cloudfront" {
  statement_id  = "CloudFrontApexInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.wake.function_name
  principal     = "cloudfront.amazonaws.com"
  source_arn    = aws_cloudfront_distribution.apex.arn
}
