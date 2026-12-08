terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.70"
    }
  }

  # ---------------------------------------------------------------------------
  # Remote state (recommended). Create the bucket/table once, then uncomment.
  #
  #   aws s3api create-bucket --bucket <BUCKET_NAME> --region <REGION> \
  #     --create-bucket-configuration LocationConstraint=<REGION>
  #   aws s3api put-bucket-versioning --bucket <BUCKET_NAME> \
  #     --versioning-configuration Status=Enabled
  #   aws dynamodb create-table --table-name <LOCK_TABLE> \
  #     --attribute-definitions AttributeName=LockID,AttributeType=S \
  #     --key-schema AttributeName=LockID,KeyType=HASH \
  #     --billing-mode PAY_PER_REQUEST
  #
  # Then run: terraform init -migrate-state
  # ---------------------------------------------------------------------------
  # backend "s3" {
  #   bucket         = "<BUCKET_NAME>"
  #   key            = "gitops-platform-demo/terraform.tfstate"
  #   region         = "eu-west-1"
  #   dynamodb_table = "<LOCK_TABLE>"
  #   encrypt        = true
  # }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = local.common_tags
  }
}
