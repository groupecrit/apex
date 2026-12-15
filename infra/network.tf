# VPC dedie a Apex : rien n'est partage avec les autres ressources du compte tooling.
# Un seul sous-reseau public (l'instance sort sur Internet pour Jira, Anthropic et ECR via sa
# propre IP publique : pas de NAT Gateway, qui couterait ~35 $/mois).

resource "aws_vpc" "apex" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true # necessaire pour le nom DNS public de l'Elastic IP (origine CloudFront)

  tags = { Name = "apex" }
}

resource "aws_internet_gateway" "apex" {
  vpc_id = aws_vpc.apex.id
  tags   = { Name = "apex" }
}

resource "aws_subnet" "public" {
  vpc_id            = aws_vpc.apex.id
  cidr_block        = var.vpc_cidr
  availability_zone = var.availability_zone

  tags = { Name = "apex-public" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.apex.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.apex.id
  }

  tags = { Name = "apex-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Seuls les serveurs de CloudFront peuvent joindre l'instance, sur le port 80. Pas de SSH :
# l'administration passe par SSM Session Manager. En plus de ce filtre, Caddy refuse toute
# requete sans l'en-tete secret pose par la distribution Apex (une autre distribution
# CloudFront ne peut donc pas s'en servir).
data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_security_group" "instance" {
  name        = "apex-instance"
  description = "Apex : HTTP depuis CloudFront uniquement"
  vpc_id      = aws_vpc.apex.id

  tags = { Name = "apex-instance" }
}

resource "aws_vpc_security_group_ingress_rule" "http_from_cloudfront" {
  security_group_id = aws_security_group.instance.id
  description       = "HTTP depuis les serveurs d'origine CloudFront"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront.id
}

resource "aws_vpc_security_group_egress_rule" "all_out" {
  security_group_id = aws_security_group.instance.id
  description       = "Sortie : ECR, SSM, Jira Cloud, API Anthropic, mises a jour"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
