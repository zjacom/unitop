#!/usr/bin/env bash
# 사이트 파일을 S3 에 올리고 CloudFront 캐시를 비웁니다.
# 사용: ./deploy.sh   (terraform apply 이후)
set -euo pipefail
cd "$(dirname "$0")"
PROFILE="${AWS_PROFILE:-unitop}"
BUCKET=$(terraform -chdir=terraform output -raw bucket_name)
DIST=$(terraform -chdir=terraform output -raw cloudfront_distribution_id)

aws s3 sync . "s3://$BUCKET" --profile "$PROFILE" --delete \
  --exclude "*" --include "*.html" --include "assets/*" --include "admin/*"
aws cloudfront create-invalidation --distribution-id "$DIST" --paths "/*" --profile "$PROFILE" >/dev/null
echo "배포 완료: $(terraform -chdir=terraform output -raw site_url)"
