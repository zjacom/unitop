# Purelymail 메일 호스팅용 DNS 레코드 (unitop@<도메인> 송수신)
# 메일함 계정은 Purelymail 에서 만듭니다. 홈페이지(A/AAAA 레코드)와는 종류가 달라 공존합니다.

locals {
  use_mail = local.use_domain && var.purelymail_ownership_proof != ""
}

# 같은 이름·종류(TXT)는 하나의 레코드 세트에 값을 함께 넣어야 한다: 소유권 증명 + SPF
resource "aws_route53_record" "mail_txt" {
  count   = local.use_mail ? 1 : 0
  zone_id = local.zone_id
  name    = var.domain_name
  type    = "TXT"
  ttl     = 300
  records = [
    var.purelymail_ownership_proof,
    "v=spf1 include:_spf.purelymail.com ~all",
  ]
}

resource "aws_route53_record" "mail_mx" {
  count   = local.use_mail ? 1 : 0
  zone_id = local.zone_id
  name    = var.domain_name
  type    = "MX"
  ttl     = 300
  records = ["50 mailserver.purelymail.com."]
}

resource "aws_route53_record" "mail_cname" {
  for_each = local.use_mail ? {
    "purelymail1._domainkey" = "key1.dkimroot.purelymail.com."
    "purelymail2._domainkey" = "key2.dkimroot.purelymail.com."
    "purelymail3._domainkey" = "key3.dkimroot.purelymail.com."
    "_dmarc"                 = "dmarcroot.purelymail.com."
    "autoconfig"             = "autoconfig.purelymail.com."
    "autodiscover"           = "autodiscover.purelymail.com."
  } : {}

  zone_id = local.zone_id
  name    = "${each.key}.${var.domain_name}"
  type    = "CNAME"
  ttl     = 300
  records = [each.value]
}

# 메일 앱(Outlook 등) 자동 설정용
resource "aws_route53_record" "mail_autodiscover_srv" {
  count   = local.use_mail ? 1 : 0
  zone_id = local.zone_id
  name    = "_autodiscover._tcp.${var.domain_name}"
  type    = "SRV"
  ttl     = 300
  records = ["0 0 443 autodiscover.purelymail.com."]
}
