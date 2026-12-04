#!/usr/bin/env bash
# Uji end-to-end ke-4 endpoint CRUD (+ list) lewat Function URL.
# Output disimpan ke docs/evidence/api-test-<waktu>.txt sebagai bukti.
set -euo pipefail
cd "$(dirname "$0")/.."
API_URL="${1:-$(cat .api_url 2>/dev/null || true)}"
[[ -z "$API_URL" ]] && { echo "Pakai: $0 <API_URL>  (atau jalankan deploy.sh dulu)"; exit 1; }
KEY="${API_KEY:-$(cat .api_key 2>/dev/null || true)}"
[[ -z "$KEY" ]] && { echo "API key tidak ada: jalankan deploy.sh atau set API_KEY"; exit 1; }
mkdir -p docs/evidence
OUT="docs/evidence/api-test-$(date +%Y%m%d-%H%M%S).txt"

req() {  # req METHOD PATH [JSON]
  local m=$1 p=$2 d=${3:-}
  echo; echo ">>> $m $p"; [[ -n "$d" ]] && echo "    body: $d"
  if [[ -n "$d" ]]; then
    curl -s -w '\n<<< HTTP %{http_code} (%{time_total}s)\n' -X "$m" "$API_URL$p" -H "x-api-key: $KEY" -H 'Content-Type: application/json' -d "$d"
  else
    curl -s -w '\n<<< HTTP %{http_code} (%{time_total}s)\n' -X "$m" "$API_URL$p" -H "x-api-key: $KEY"
  fi
}

{
  echo "=== SiagaBantu - uji API $API_URL ($(date -u +%FT%TZ)) ==="

  echo; echo "### 1. CREATE"
  CREATE=$(curl -s -w '
%{http_code}' -X POST "$API_URL/requests" -H "x-api-key: $KEY" -H 'Content-Type: application/json' -d '{
    "poskoName":"Posko Banjir Kampung Melayu","location":"Jatinegara, Jakarta Timur",
    "itemName":"Nasi bungkus","category":"PANGAN","quantity":200,"unit":"bungkus",
    "urgency":"KRITIS","contactName":"Bu Rina","contactPhone":"081234567890"}')
  CODE=${CREATE##*$'
'}; CREATE=${CREATE%$'
'*}
  echo "$CREATE"; echo "<<< HTTP $CODE"
  ID=$(echo "$CREATE" | python3 -c 'import sys,json;print(json.load(sys.stdin)["requestId"])')
  echo "requestId = $ID"

  echo; echo "### 2. READ";            req GET "/requests/$ID"
  echo; echo "### 3. UPDATE (status)"; req PUT "/requests/$ID" '{"status":"DIPROSES","notes":"Disiapkan dapur umum RW 05"}'
  echo; echo "### 3b. UPDATE ditolak (lompat status)"; req PUT "/requests/$ID" '{"status":"BARU"}'
  echo; echo "### 3c. Validasi ditolak"; req POST "/requests" '{"poskoName":"X","quantity":-1}'
  echo; echo "### LIST (bonus)";       req GET "/requests?urgency=KRITIS"
  echo; echo "### 4. DELETE";          req DELETE "/requests/$ID"
  echo; echo "### 5. READ setelah delete (harus 404)"; req GET "/requests/$ID"
} 2>&1 | tee "$OUT"

echo; echo "Disimpan ke $OUT"
