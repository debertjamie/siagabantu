#!/usr/bin/env bash
# Hapus semua resource SiagaBantu agar kredit tidak terpakai.
# Jalankan hanya jika bukti sudah diambil.
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/config.sh

read -r -p "Hapus Lambda + Function URL dan bucket $BUCKET_NAME (data ikut hilang)? ketik 'ya': " OK
[[ "$OK" == "ya" ]] || { echo "Dibatalkan."; exit 0; }

aws lambda delete-function --function-name "$FUNCTION_NAME" && echo "Lambda + Function URL dihapus"
aws logs delete-log-group --log-group-name "/aws/lambda/$FUNCTION_NAME" 2>/dev/null && echo "Log group dihapus"
if aws s3api head-bucket --bucket "$BUCKET_NAME" >/dev/null 2>&1; then
  aws s3 rm "s3://$BUCKET_NAME" --recursive >/dev/null
  aws s3api delete-bucket --bucket "$BUCKET_NAME" && echo "Bucket dihapus"
fi
rm -f .api_url .api_key
echo "Selesai."
