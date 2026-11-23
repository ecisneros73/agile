# -----------------------------
# IAM Role for the Lambda
# -----------------------------
resource "aws_iam_role" "lambda_au16" {
  name = "sunetprod-foundation-lamAu16-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_basic_execution" {
  role       = aws_iam_role.lambda_au16.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy_attachment" "lambda_vpc_access" {
  role       = aws_iam_role.lambda_au16.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

# -----------------------------
# Inline policy: Secrets Manager + Logs Insights access
# -----------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

resource "aws_iam_role_policy" "lambda_au16_policy" {
  name = "sunetprod-foundation-lamAu16-default-policy"
  role = aws_iam_role.lambda_au16.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:DescribeSecret",
          "secretsmanager:GetSecretValue"
        ]
        Resource = [
          "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:appian_postgres/au16-??????",
          "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:au16-??????",
          "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:au16/ca_cert.pem-??????",
          "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:au16/crt.pem-??????",
          "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:au16/key.pem-??????",
          "arn:aws:secretsmanager:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:secret:keycloak/au16-??????"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "logs:DescribeLogGroups",
          "logs:DescribeLogStreams",
          "logs:FilterLogEvents",
          "logs:GetLogEvents",
          "logs:GetLogGroupFields"
        ]
        Resource = aws_cloudwatch_log_group.logs["appian_user_management_audit"].arn
      },
      {
        Sid    = "CloudWatchLogsInsightsStartQuery"
        Effect = "Allow"
        Action = "logs:StartQuery"
        Resource = [
          aws_cloudwatch_log_group.logs["appian_user_management_audit"].arn,
          "${aws_cloudwatch_log_group.logs["appian_user_management_audit"].arn}:*"
        ]
      },
      {
        Sid      = "CloudWatchLogsInsightsQueryManagement"
        Effect   = "Allow"
        Action   = ["logs:DescribeLogGroups", "logs:GetQueryResults", "logs:StopQuery"]
        Resource = "*"
      }
    ]
  })
}

# -----------------------------
# The Lambda Function
# -----------------------------
resource "aws_lambda_function" "au16_logger" {
  function_name = "sunetprod-foundation-au16-logger"
  description   = "Lambda function that publishes AU-16 log messages (Appian, Keycloak, PKP)"

  s3_bucket = "p-up-cdk-01"
  s3_key    = "753415742c9f657d113c07d697f380bbf9885b5f8889c0c851849f0cfc6e6a97.zip"

  handler = "main.lambda_handler"
  runtime = "python3.12"
  timeout = 60

  role = aws_iam_role.lambda_au16.arn

  environment {
    variables = {
      CLASS_ENV   = "SUNET-PROD"
      POSTMAN_URL = "https://dev.appian.postman-dev.dodiis.mil"
      SEND_TO_AU16 = "True"
    }
  }

  vpc_config {
    subnet_ids         = ["subnet-sunetsubnetprod-1", "subnet-sunetsubnetprod-2"]
    security_group_ids = ["sg-sunetsgprod"]
  }

  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.logs["au16_logging_lambda"].name
  }

  depends_on = [aws_iam_role_policy.lambda_au16_policy]
}

# -----------------------------
# Subscription filters -> trigger Lambda
# -----------------------------
locals {
  au16_subscription_sources = {
    "ali_sub" = "appian_login_dpp"
    "alo_sub" = "appian_logout_dpp"
    "adel_sub" = "appian_deletion_dpp"
    "asul_sub" = "appian_sites_usage_dpp"
    "afad_sub" = "appian_file_attachment_downloads_dpp"
    "mml_sub"  = "mission_manager_au16_events"
  }
}

resource "aws_lambda_permission" "au16_sub_permissions" {
  for_each      = local.au16_subscription_sources
  statement_id  = "AllowInvoke-${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.au16_logger.function_name
  principal     = "logs.amazonaws.com"
  source_arn    = aws_cloudwatch_log_group.logs[each.value].arn
}

resource "aws_cloudwatch_log_subscription_filter" "au16_subs" {
  for_each        = local.au16_subscription_sources
  name            = "${each.key}-filter"
  log_group_name  = aws_cloudwatch_log_group.logs[each.value].name
  filter_pattern  = ""
  destination_arn = aws_lambda_function.au16_logger.arn

  depends_on = [aws_lambda_permission.au16_sub_permissions]
}

# Special case: k8s_logs filtered for "AU16" "PKP"
resource "aws_lambda_permission" "pkp_sub_permission" {
  statement_id  = "AllowInvoke-pkpSub"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.au16_logger.function_name
  principal     = "logs.amazonaws.com"
  source_arn    = "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:k8s_logs:*"
}

resource "aws_cloudwatch_log_subscription_filter" "pkp_sub" {
  name            = "pkp-filter"
  log_group_name  = "k8s_logs"
  filter_pattern  = "\"AU16\" \"PKP\""
  destination_arn = aws_lambda_function.au16_logger.arn

  depends_on = [aws_lambda_permission.pkp_sub_permission]
}