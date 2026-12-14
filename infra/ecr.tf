resource "aws_ecr_repository" "apex" {
  name                 = "apex"
  image_tag_mutability = "IMMUTABLE" # un tag = un commit, jamais reecrit

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "apex" {
  repository = aws_ecr_repository.apex.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Garder les 15 dernieres images (retour arriere possible)"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 15
      }
      action = { type = "expire" }
    }]
  })
}
