#!/usr/bin/env bash
# Deploy SiagaBantu: S3 -> Lambda -> Function URL.
# dynamodb:CreateTable ditolak di sandbox, lihat docs/evidence/deploy-attempt-20261126.txt
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/config.sh

echo "== Akun: $ACCOUNT_ID | Region: $AWS_REGION | Role: $ROLE_ARN"

# --- 1. S3
if aws s3api head-bucket --bucket "$BUCKET_NAME" >/dev/null 2>&1; then
  echo "[1/5] Bucket $BUCKET_NAME sudah ada"
else
  echo "[1/5] Membuat bucket $BUCKET_NAME"
  aws s3api create-bucket --bucket "$BUCKET_NAME" >/dev/null
  aws s3api wait bucket-exists --bucket "$BUCKET_NAME"
fi
# Pastikan bucket privat + kasih tag (abaikan kalau tidak diizinkan)
aws s3api put-public-access-block --bucket "$BUCKET_NAME" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true 2>/dev/null || true
aws s3api put-bucket-tagging --bucket "$BUCKET_NAME" \
  --tagging 'TagSet=[{Key=Project,Value=SiagaBantu}]' 2>/dev/null || true

# --- 2. Paket kode
echo "[2/5] Mengemas kode Lambda"
mkdir -p build
python3 - <<'PY'
import zipfile
with zipfile.ZipFile("build/function.zip", "w", zipfile.ZIP_DEFLATED) as z:
    z.write("src/lambda_function.py", "lambda_function.py")
PY

# API key dibuat sekali dan disimpan di .api_key (tidak ikut di-commit)
[[ -s .api_key ]] || (umask 077; python3 -c 'import secrets; print(secrets.token_hex(24))' > .api_key)
ENV_VARS="Variables={BUCKET_NAME=$BUCKET_NAME,API_KEY=$(cat .api_key)}"

# --- 3. Lambda
if aws lambda get-function --function-name "$FUNCTION_NAME" >/dev/null 2>&1; then
  echo "[3/5] Memperbarui kode Lambda $FUNCTION_NAME"
  aws lambda update-function-code --function-name "$FUNCTION_NAME" \
    --zip-file fileb://build/function.zip >/dev/null
  aws lambda wait function-updated --function-name "$FUNCTION_NAME"
  aws lambda update-function-configuration --function-name "$FUNCTION_NAME" \
    --environment "$ENV_VARS" >/dev/null
  aws lambda wait function-updated --function-name "$FUNCTION_NAME"
else
  echo "[3/5] Membuat Lambda $FUNCTION_NAME dengan LabRole"
  aws lambda create-function \
    --function-name "$FUNCTION_NAME" \
    --runtime "$RUNTIME" \
    --handler lambda_function.lambda_handler \
    --role "$ROLE_ARN" \
    --zip-file fileb://build/function.zip \
    --timeout 10 --memory-size 128 \
    --environment "$ENV_VARS" \
    --tags "$TAGS" >/dev/null
  aws lambda wait function-active --function-name "$FUNCTION_NAME"
fi
LAMBDA_ARN=$(aws lambda get-function --function-name "$FUNCTION_NAME" --query Configuration.FunctionArn --output text)

# Log hanya disimpan 7 hari agar tidak menumpuk biaya (abaikan jika tidak diizinkan)
aws logs create-log-group --log-group-name "/aws/lambda/$FUNCTION_NAME" 2>/dev/null || true
aws logs put-retention-policy --log-group-name "/aws/lambda/$FUNCTION_NAME" --retention-in-days 7 2>/dev/null || true

# Pengaman kredit: maks 5 eksekusi bersamaan, sisanya dapat HTTP 429
aws lambda put-function-concurrency --function-name "$FUNCTION_NAME" \
  --reserved-concurrent-executions "$RESERVED_CONCURRENCY" >/dev/null

# --- 4. Function URL
CORS='AllowOrigins=*,AllowMethods=GET,POST,PUT,DELETE,AllowHeaders=content-type,x-api-key'
if aws lambda get-function-url-config --function-name "$FUNCTION_NAME" >/dev/null 2>&1; then
  echo "[4/5] Function URL sudah ada, memperbarui CORS"
  aws lambda update-function-url-config --function-name "$FUNCTION_NAME" --auth-type NONE --cors "$CORS" >/dev/null
else
  echo "[4/5] Membuat Function URL"
  aws lambda create-function-url-config --function-name "$FUNCTION_NAME" --auth-type NONE --cors "$CORS" >/dev/null
fi

# --- 5. Izin invoke
echo "[5/5] Memberi izin publik memanggil Function URL"
aws lambda add-permission --function-name "$FUNCTION_NAME" \
  --statement-id function-url-public --action lambda:InvokeFunctionUrl \
  --principal '*' --function-url-auth-type NONE >/dev/null 2>&1 \
  || echo "      (izin InvokeFunctionUrl sudah ada)"
aws lambda add-permission --function-name "$FUNCTION_NAME" \
  --statement-id function-url-invoke --action lambda:InvokeFunction \
  --principal '*' --invoked-via-function-url >/dev/null 2>&1 \
  || echo "      (izin InvokeFunction sudah ada)"

API_URL=$(aws lambda get-function-url-config --function-name "$FUNCTION_NAME" --query FunctionUrl --output text)
API_URL="${API_URL%/}"
echo "$API_URL" > .api_url
cat <<EOF

✅ Deploy selesai
   S3 bucket : arn:aws:s3:::$BUCKET_NAME
   Lambda    : $LAMBDA_ARN
   API URL   : $API_URL
   API key   : tersimpan di .api_key (kirim lewat header x-api-key)
Langkah berikutnya: ./scripts/test-api.sh
EOF
