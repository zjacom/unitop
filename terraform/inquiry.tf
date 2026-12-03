# 문의 접수·관리: CloudFront(/api/*) → API Gateway → Lambda → DynamoDB
#                관리자: 비밀번호 로그인 → 서명 토큰이 있어야 /api/admin/* 사용 가능

locals {
  site_origin = local.use_domain ? "https://${var.domain_name}" : "https://${aws_cloudfront_distribution.site.domain_name}"
}

# ---------------------------------------------------------------- 저장소
resource "aws_dynamodb_table" "inquiries" {
  name         = "unitop-inquiries"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true
  }
}

# ---------------------------------------------------------------- 알림 (링크만 담은 메일, 수신자는 관리자 페이지에서 관리)
resource "aws_sns_topic" "inquiry" {
  name = "unitop-new-inquiry"
}

# 알림 받는 이메일은 Terraform 이 아니라 관리자 페이지(/admin)에서 추가·삭제합니다.

# ---------------------------------------------------------------- 관리자 비밀번호 (해시만 SSM 에 저장)
# 값은 Terraform 이 아니라 ../set-admin-password.sh 로 설정합니다. (비밀번호가 state 에 남지 않음)
resource "aws_ssm_parameter" "admin_password" {
  name  = "/unitop/admin-password"
  type  = "SecureString"
  value = "UNSET"

  lifecycle {
    ignore_changes = [value]
  }
}

# ---------------------------------------------------------------- Lambda
data "archive_file" "submit" {
  type        = "zip"
  source_file = "${path.module}/lambda/submit.py"
  output_path = "${path.module}/.build/submit.zip"
}

data "archive_file" "admin" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/admin"
  excludes    = ["__pycache__"]
  output_path = "${path.module}/.build/admin.zip"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "submit" {
  name               = "unitop-inquiry-submit"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role" "admin" {
  name               = "unitop-inquiry-admin"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_iam_role_policy" "submit" {
  role = aws_iam_role.submit.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["dynamodb:PutItem"], Resource = aws_dynamodb_table.inquiries.arn },
      { Effect = "Allow", Action = ["sns:Publish"], Resource = aws_sns_topic.inquiry.arn },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.submit.arn}:*" },
    ]
  })
}

resource "aws_iam_role_policy" "admin" {
  role = aws_iam_role.admin.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["dynamodb:Scan", "dynamodb:GetItem", "dynamodb:UpdateItem", "dynamodb:DeleteItem"], Resource = aws_dynamodb_table.inquiries.arn },
      { Effect = "Allow", Action = ["sns:Subscribe", "sns:Unsubscribe", "sns:ListSubscriptionsByTopic"], Resource = aws_sns_topic.inquiry.arn },
      { Effect = "Allow", Action = ["ssm:GetParameter"], Resource = aws_ssm_parameter.admin_password.arn },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.admin.arn}:*" },
    ]
  })
}

resource "aws_cloudwatch_log_group" "submit" {
  name              = "/aws/lambda/unitop-inquiry-submit"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "admin" {
  name              = "/aws/lambda/unitop-inquiry-admin"
  retention_in_days = 90 # 관리자 접근 기록
}

resource "aws_lambda_function" "submit" {
  function_name    = "unitop-inquiry-submit"
  role             = aws_iam_role.submit.arn
  runtime          = "python3.12"
  handler          = "submit.handler"
  filename         = data.archive_file.submit.output_path
  source_code_hash = data.archive_file.submit.output_base64sha256
  timeout          = 10
  memory_size      = 128

  environment {
    variables = {
      TABLE          = aws_dynamodb_table.inquiries.name
      TOPIC_ARN      = aws_sns_topic.inquiry.arn
      ADMIN_URL      = "${local.site_origin}/admin/"
      RETENTION_DAYS = tostring(var.retention_days)
    }
  }

  depends_on = [aws_cloudwatch_log_group.submit]
}

resource "aws_lambda_function" "admin" {
  function_name    = "unitop-inquiry-admin"
  role             = aws_iam_role.admin.arn
  runtime          = "python3.12"
  handler          = "admin.handler"
  filename         = data.archive_file.admin.output_path
  source_code_hash = data.archive_file.admin.output_base64sha256
  timeout          = 15
  memory_size      = 256

  environment {
    variables = {
      TABLE          = aws_dynamodb_table.inquiries.name
      TOPIC_ARN      = aws_sns_topic.inquiry.arn
      PASSWORD_PARAM = aws_ssm_parameter.admin_password.name
    }
  }

  depends_on = [aws_cloudwatch_log_group.admin]
}

# ---------------------------------------------------------------- API Gateway (HTTP API)
resource "aws_apigatewayv2_api" "inquiry" {
  name          = "unitop-inquiry"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "submit" {
  api_id                 = aws_apigatewayv2_api.inquiry.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.submit.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_integration" "admin" {
  api_id                 = aws_apigatewayv2_api.inquiry.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.admin.invoke_arn
  payload_format_version = "2.0"
}

# 공개: 문의 접수만
resource "aws_apigatewayv2_route" "submit" {
  api_id    = aws_apigatewayv2_api.inquiry.id
  route_key = "POST /api/inquiries"
  target    = "integrations/${aws_apigatewayv2_integration.submit.id}"
}

# 관리자: 로그인은 공개(시도 제한 있음), 나머지는 Lambda 가 토큰을 검사한다.
resource "aws_apigatewayv2_route" "admin" {
  for_each = toset([
    "POST /api/admin/login",
    "GET /api/admin/inquiries",
    "GET /api/admin/inquiries/{id}",
    "PATCH /api/admin/inquiries/{id}",
    "DELETE /api/admin/inquiries/{id}",
    "GET /api/admin/recipients",
    "POST /api/admin/recipients",
    "DELETE /api/admin/recipients",
  ])

  api_id    = aws_apigatewayv2_api.inquiry.id
  route_key = each.value
  target    = "integrations/${aws_apigatewayv2_integration.admin.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.inquiry.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = 20
    throttling_rate_limit  = 10
  }

  # 스팸·남용 방지: 공개 접수 API 는 더 낮게 제한
  route_settings {
    route_key              = aws_apigatewayv2_route.submit.route_key
    throttling_burst_limit = 5
    throttling_rate_limit  = 2
  }

  # 비밀번호 대입 공격 방지: 로그인 시도는 초당 1회 수준으로 제한
  route_settings {
    route_key              = aws_apigatewayv2_route.admin["POST /api/admin/login"].route_key
    throttling_burst_limit = 3
    throttling_rate_limit  = 1
  }
}

resource "aws_lambda_permission" "submit" {
  statement_id  = "AllowApiGatewaySubmit"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.submit.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.inquiry.execution_arn}/*/*"
}

resource "aws_lambda_permission" "admin" {
  statement_id  = "AllowApiGatewayAdmin"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.admin.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.inquiry.execution_arn}/*/*"
}
