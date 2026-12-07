# S3 bucket for the Terraform state of one Region (infra/cluster and infra/platform). One bucket per Region, so
# Regions stay fully independent. This root itself keeps local state, one local workspace per Region:
#   terraform workspace new ap-southeast-3
#   terraform plan -out=planfile -var region=ap-southeast-3
terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "region" {
  type = string
}

variable "bucket_prefix" {
  description = "Bucket name is <bucket_prefix>-<account id>-<region>"
  type        = string
  default     = "ai-inference-tfstate"
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { project = "ai-inference" }
  }
}

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "state" {
  bucket = "${var.bucket_prefix}-${data.aws_caller_identity.current.account_id}-${var.region}"
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

output "bucket" {
  value = aws_s3_bucket.state.bucket
}
