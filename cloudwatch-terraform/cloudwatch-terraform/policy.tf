# -----------------------------
# Data sources needed for ARN building
# -----------------------------
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# -----------------------------
# IAM Policy (inline, attached to Lambda role)
# -----------------------------
resource "aws_iam_role_policy" "lambda_au16_default_policy" {
  name = "sunetprodfoundationlamAu16ServiceRoleDefaultPolicy"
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
        Resource = aws_cloudwatch_log_group.appian_user_management_audit.arn
      },
      {
        Sid    = "CloudWatchLogsInsightsStartQuery"
        Effect = "Allow"
        Action = "logs:StartQuery"
        Resource = [
          aws_cloudwatch_log_group.appian_user_management_audit.arn,
          "${aws_cloudwatch_log_group.appian_user_management_audit.arn}:*"
        ]
      },
      {
        Sid    = "CloudWatchLogsInsightsQueryManagement"
        Effect = "Allow"
        Action = [
          "logs:DescribeLogGroups",
          "logs:GetQueryResults",
          "logs:StopQuery"
        ]
        Resource = "*"
      }
    ]
  })
}