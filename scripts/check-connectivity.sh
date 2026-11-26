#!/usr/bin/env bash
# Output disimpan ke docs/evidence/connectivity-<waktu>.txt
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/evidence
OUT="docs/evidence/connectivity-$(date +%Y%m%d-%H%M%S).txt"

{
  echo "=== SiagaBantu - cek konektivitas AWS ($(date -u +%FT%TZ)) ==="
  echo; echo "--- 1. Identitas (STS) ---"
  aws sts get-caller-identity
  source scripts/config.sh
  echo; echo "--- 2. Region aktif ---"; echo "$AWS_REGION"
  echo; echo "--- 3. IAM role untuk Lambda (terpilih: $ROLE_NAME) ---"
  aws iam get-role --role-name "$ROLE_NAME" --query 'Role.{Name:RoleName,Arn:Arn,Created:CreateDate}' \
    || echo "(iam:GetRole dibatasi – ARN diasumsikan: $ROLE_ARN)"
  echo "Role lain yang bisa dipakai Lambda:"
  aws iam list-roles --query "Roles[?contains(to_string(AssumeRolePolicyDocument), 'lambda.amazonaws.com')].RoleName" \
    || echo "(iam:ListRoles dibatasi)"
  echo; echo "--- 4. Akses S3 ---"
  aws s3api list-buckets --query 'Buckets[].Name'
  echo; echo "--- 5. Akses Lambda ---"
  aws lambda list-functions --query 'Functions[].FunctionName'
  echo; echo "--- 6. Function URL SiagaBantu (jika sudah deploy) ---"
  aws lambda get-function-url-config --function-name "$FUNCTION_NAME" --query FunctionUrl     || echo "(belum ada)"
} 2>&1 | tee "$OUT"

echo; echo "Disimpan ke $OUT"
