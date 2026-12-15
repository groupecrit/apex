# Distribution CloudFront devant Apex : HTTPS (certificat ACM), SSO CRIT en bordure
# (edge_auth.tf), page de reveil quand l'instance est arretee (wake.tf).
#
#   /_apex/wake      -> fonction Lambda de reveil (URL de fonction, signature OAC)
#   /_apex/*         -> bucket S3 (page "Apex demarre...")
#   /_next/static/*  -> instance, mis en cache (fichiers versionnes par Next.js)
#   tout le reste    -> instance, sans cache

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

# Transmet tout ce qu'envoie le navigateur (cookies, en-tetes, parametres) + les en-tetes
# CloudFront, dont CloudFront-Viewer-Address (adresse reelle du visiteur, lue par Caddy).
data "aws_cloudfront_origin_request_policy" "all_viewer_and_cf" {
  name = "Managed-AllViewerAndCloudFrontHeaders-2022-06"
}

data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

resource "aws_cloudfront_origin_access_control" "s3" {
  name                              = "apex-static"
  description                       = "Apex : lecture du bucket de la page de reveil"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_origin_access_control" "wake" {
  name                              = "apex-wake"
  description                       = "Apex : appel de la fonction de reveil"
  origin_access_control_origin_type = "lambda"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

locals {
  origin_instance = "apex-instance"
  origin_static   = "apex-static"
  origin_wake     = "apex-wake"
  wake_url_host   = replace(replace(aws_lambda_function_url.wake.function_url, "https://", ""), "/", "")
}

resource "aws_cloudfront_distribution" "apex" {
  enabled         = true
  is_ipv6_enabled = true
  comment         = "Apex - ${var.site_domain}"
  aliases         = [var.site_domain]
  price_class     = "PriceClass_100"
  http_version    = "http2and3"

  # --- Origines ---

  origin {
    origin_id   = local.origin_instance
    domain_name = aws_eip.apex.public_dns

    custom_origin_config {
      http_port                = 80
      https_port               = 443
      origin_protocol_policy   = "http-only"
      origin_ssl_protocols     = ["TLSv1.2"]
      origin_read_timeout      = 60 # imports assistes par IA : reponses parfois longues
      origin_keepalive_timeout = 5
    }

    # Instance arretee : on abandonne vite (1 essai, 3 s) pour afficher la page de reveil.
    connection_attempts = 1
    connection_timeout  = 3

    custom_header {
      name  = "X-Origin-Verify"
      value = random_id.origin_verify.hex
    }
  }

  origin {
    origin_id                = local.origin_static
    domain_name              = aws_s3_bucket.static.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.s3.id
  }

  origin {
    origin_id                = local.origin_wake
    domain_name              = local.wake_url_host
    origin_access_control_id = aws_cloudfront_origin_access_control.wake.id

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # --- Comportements ---

  default_cache_behavior {
    target_origin_id         = local.origin_instance
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer_and_cf.id
    compress                 = true

    lambda_function_association {
      event_type   = "viewer-request"
      lambda_arn   = aws_lambda_function.edge_auth.qualified_arn
      include_body = false
    }
  }

  ordered_cache_behavior {
    path_pattern           = "/_next/static/*"
    target_origin_id       = local.origin_instance
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
    compress               = true

    lambda_function_association {
      event_type   = "viewer-request"
      lambda_arn   = aws_lambda_function.edge_auth.qualified_arn
      include_body = false
    }
  }

  ordered_cache_behavior {
    path_pattern             = "/_apex/wake"
    target_origin_id         = local.origin_wake
    viewer_protocol_policy   = "https-only"
    allowed_methods          = ["GET", "HEAD"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id

    lambda_function_association {
      event_type   = "viewer-request"
      lambda_arn   = aws_lambda_function.edge_auth.qualified_arn
      include_body = false
    }
  }

  ordered_cache_behavior {
    path_pattern           = "/_apex/*"
    target_origin_id       = local.origin_static
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.disabled.id

    lambda_function_association {
      event_type   = "viewer-request"
      lambda_arn   = aws_lambda_function.edge_auth.qualified_arn
      include_body = false
    }
  }

  # --- Instance arretee ou en train de demarrer : page de reveil ---

  dynamic "custom_error_response" {
    for_each = [502, 503, 504]
    content {
      error_code            = custom_error_response.value
      response_code         = 503
      response_page_path    = "/_apex/wake.html"
      error_caching_min_ttl = 0
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.site.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}
