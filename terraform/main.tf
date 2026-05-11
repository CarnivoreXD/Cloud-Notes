terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "us-east-2"
}

variable "bucket_name" {
  default = "cloud-notes-seawolves-2026"
}

variable "flask_secret" {
  sensitive = true
}

# --- S3 bucket for notes ---
resource "aws_s3_bucket" "notes" {
  bucket = var.bucket_name
}

resource "aws_s3_bucket_public_access_block" "notes" {
  bucket                  = aws_s3_bucket.notes.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# --- ECR repo for the Docker image ---
resource "aws_ecr_repository" "app" {
  name = "cloud-notes"
}

# --- IAM role App Runner uses to pull the image from ECR ---
resource "aws_iam_role" "ecr_access" {
  name = "cloud-notes-ecr-access"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "build.apprunner.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecr_access" {
  role       = aws_iam_role.ecr_access.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSAppRunnerServicePolicyForECRAccess"
}

# --- IAM role the running container uses to talk to S3 ---
resource "aws_iam_role" "app_instance" {
  name = "cloud-notes-instance"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "tasks.apprunner.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "s3_access" {
  role = aws_iam_role.app_instance.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.notes.arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = aws_s3_bucket.notes.arn
      }
    ]
  })
}

# --- Cognito user pool for login ---
resource "aws_cognito_user_pool" "main" {
  name                     = "cloud-notes-pool"
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]
}

resource "aws_cognito_user_pool_domain" "main" {
  domain       = "cloud-notes-seawolves"
  user_pool_id = aws_cognito_user_pool.main.id
}

resource "aws_cognito_user_pool_client" "app" {
  name                                 = "cloud-notes-client"
  user_pool_id                         = aws_cognito_user_pool.main.id
  generate_secret                      = true
  callback_urls                        = ["http://localhost:8080/callback"]
  logout_urls                          = ["http://localhost:8080/"]
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "email"]
  allowed_oauth_flows_user_pool_client = true
  supported_identity_providers         = ["COGNITO"]
}

# --- App Runner service (the actual running app) ---
resource "aws_apprunner_service" "app" {
  service_name = "cloud-notes"

  source_configuration {
    authentication_configuration {
      access_role_arn = aws_iam_role.ecr_access.arn
    }
    image_repository {
      image_repository_type = "ECR"
      image_identifier      = "${aws_ecr_repository.app.repository_url}:latest"
      image_configuration {
        port = "8080"
        runtime_environment_variables = {
          SECRET_KEY     = var.flask_secret
          COGNITO_DOMAIN = "https://${aws_cognito_user_pool_domain.main.domain}.auth.us-east-2.amazoncognito.com"
          CLIENT_ID      = aws_cognito_user_pool_client.app.id
          CLIENT_SECRET  = aws_cognito_user_pool_client.app.client_secret
          BUCKET         = aws_s3_bucket.notes.id
          AWS_REGION     = "us-east-2"
        }
      }
    }
  }

  instance_configuration {
    instance_role_arn = aws_iam_role.app_instance.arn
  }
}

# --- Output the URL so you can find your deployed app ---
output "app_url" {
  value = "https://${aws_apprunner_service.app.service_url}"
}
