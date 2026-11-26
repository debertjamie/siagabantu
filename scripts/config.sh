# Konfigurasi bersama untuk semua skrip. Ubah di sini saja.
export AWS_REGION="${AWS_REGION:-us-east-1}"          # AWS Academy biasanya: us-east-1 / us-west-2
export AWS_DEFAULT_REGION="$AWS_REGION"
export PROJECT="siagabantu"
export FUNCTION_NAME="siagabantu-requests-handler"
export RESERVED_CONCURRENCY="${RESERVED_CONCURRENCY:-5}"   # ganti throttling API Gateway
export RUNTIME="${RUNTIME:-python3.12}"
export TAGS="Project=SiagaBantu,Course=CloudComputing"

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
export ACCOUNT_ID
export BUCKET_NAME="${BUCKET_NAME:-siagabantu-requests-$ACCOUNT_ID}"   # nama bucket harus unik di seluruh AWS

# Urutan: ROLE_NAME dari env (jika di-set) -> LabRole -> role lain yang bisa dipakai Lambda.
if [[ -z "${ROLE_NAME:-}" ]]; then
  if aws iam get-role --role-name LabRole >/dev/null 2>&1; then
    ROLE_NAME="LabRole"
  else
    ROLE_NAME="$(aws iam list-roles \
      --query "Roles[?contains(to_string(AssumeRolePolicyDocument), 'lambda.amazonaws.com')].RoleName | [0]" \
      --output text 2>/dev/null)"
    [[ "$ROLE_NAME" == "None" || -z "$ROLE_NAME" ]] && ROLE_NAME="LabRole"   # asumsi terakhir
  fi
fi
export ROLE_NAME
export ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/${ROLE_NAME}"
