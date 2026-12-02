output "bucket_name" {
  value = aws_s3_bucket.site.id
}

output "cloudfront_distribution_id" {
  value = aws_cloudfront_distribution.site.id
}

output "cloudfront_url" {
  value = "https://${aws_cloudfront_distribution.site.domain_name}"
}

output "site_url" {
  value = local.use_domain ? "https://${var.domain_name}" : "https://${aws_cloudfront_distribution.site.domain_name}"
}

output "name_servers" {
  description = "도메인 등록처에서 이 네임서버로 변경하세요 (호스팅 영역을 새로 만든 경우)"
  value       = local.use_domain && var.create_hosted_zone ? aws_route53_zone.main[0].name_servers : []
}

output "admin_url" {
  value = "${local.site_origin}/admin/"
}
