variable "aws_profile" {
  description = "AWS CLI 프로필 이름"
  type        = string
  default     = "unitop"
}

variable "region" {
  description = "기본 리전 (S3 버킷 등)"
  type        = string
  default     = "ap-northeast-2"
}

variable "domain_name" {
  description = "루트 도메인 (예: example.com). 비워두면 CloudFront 기본 주소(*.cloudfront.net)만 사용합니다."
  type        = string
  default     = ""
}

variable "create_hosted_zone" {
  description = "domain_name 이 있을 때 Route 53 호스팅 영역을 새로 만들지 여부. 이미 있으면 false 로 하고 hosted_zone_id 를 지정하세요."
  type        = bool
  default     = true
}

variable "hosted_zone_id" {
  description = "create_hosted_zone = false 일 때 사용할 기존 호스팅 영역 ID"
  type        = string
  default     = ""
}

variable "include_www" {
  description = "www.<domain_name> 도 함께 연결할지 여부"
  type        = bool
  default     = true
}

variable "retention_days" {
  description = "문의 보관 기간(일). 지나면 DynamoDB TTL 로 자동 삭제됩니다. 개인정보처리방침의 보유기간과 맞추세요."
  type        = number
  default     = 365
}

variable "purelymail_ownership_proof" {
  description = "Purelymail 도메인 소유권 증명 값 (purelymail_ownership_proof=... 전체). 비우면 메일 레코드를 만들지 않습니다."
  type        = string
  default     = ""
}
