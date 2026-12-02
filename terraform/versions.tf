terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.0"
    }
  }

  # 초기에는 로컬 state를 사용합니다. (terraform.tfstate 는 git 에 올리지 않습니다)
  # 팀으로 운영하게 되면 S3 backend 로 옮기세요:
  # backend "s3" {
  #   bucket       = "<state 버킷>"
  #   key          = "unitop/terraform.tfstate"
  #   region       = "ap-northeast-2"
  #   profile      = "unitop"
  #   use_lockfile = true
  # }
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile

  default_tags {
    tags = {
      Project   = "unitop"
      ManagedBy = "terraform"
    }
  }
}

# CloudFront 용 ACM 인증서는 반드시 us-east-1 에서 발급해야 합니다.
provider "aws" {
  alias   = "us_east_1"
  region  = "us-east-1"
  profile = var.aws_profile

  default_tags {
    tags = {
      Project   = "unitop"
      ManagedBy = "terraform"
    }
  }
}
