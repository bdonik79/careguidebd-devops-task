terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bucket, key and region come from envs/<env>.s3.tfbackend, so each
  # environment has its own state file.
  backend "s3" {
    encrypt      = true
    use_lockfile = true # S3 native state locking
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "devops-task"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
