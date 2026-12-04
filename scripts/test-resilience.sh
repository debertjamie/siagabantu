#!/usr/bin/env bash
# Uji persistensi, keamanan, dan failure/recovery. Jalankan di CloudShell setelah deploy.sh.
# Lambda sempat dimatikan dan dihapus, lalu dipulihkan. Kalau terputus di tengah: jalankan deploy.sh lagi.
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/config.sh
[[ -s .api_url && -s .api_key ]] || { echo "Jalankan ./scripts/deploy.sh dulu"; exit 1; }
API_URL=$(cat .api_url); KEY=$(cat .api_key)
mkdir -p docs/evidence
OUT="docs/evidence/resilience-test-$(date +%Y%m%d-%H%M%S).txt"
TICKET='{"poskoName":"Posko Uji","location":"Cianjur","itemName":"Selimut","category":"SANDANG","quantity":10,"unit":"lembar","urgency":"TINGGI","contactName":"Bu Rina","contactPhone":"081234567890"}'

call() {  # call METHOD PATH [JSON] [KEY] -> BODY, CODE
  local out
  out=$(curl -s -m 20 -w '\n%{http_code}' -X "$1" "$API_URL$2" -H "x-api-key: ${4-$KEY}" \
        -H 'Content-Type: application/json' ${3:+-d "$3"})
  CODE=${out##*$'\n'}; BODY=${out%$'\n'*}
}

FAILED=0
check() {  # check NAMA HARAPAN HASIL
  if [[ "$2" == "$3" ]]; then echo "PASS  $1 ($3)"; else echo "FAIL  $1 (harap: $2, dapat: $3)"; FAILED=$((FAILED + 1)); fi
}

wait_code() {  # tunggu sampai GET tiket mengembalikan kode tertentu (maks 60 detik)
  for _ in {1..30}; do call GET "/requests/$ID"; [[ "$CODE" == "$1" ]] && return; sleep 2; done
}

run() {
  echo "=== SiagaBantu - uji ketahanan ($(date -u +%FT%TZ)) ==="
  call POST /requests "$TICKET"; check "Buat tiket uji" 201 "$CODE"
  ID=$(python3 -c 'import sys,json; print(json.load(sys.stdin).get("requestId",""))' <<<"$BODY" 2>/dev/null)
  [[ -n "$ID" ]] || { echo "Tiket gagal dibuat, uji dihentikan: $BODY"; return 1; }
  call GET "/requests/$ID"; local before=$BODY

  echo; echo "### 1. Persistensi: data tetap ada setelah Lambda restart"
  aws lambda update-function-configuration --function-name "$FUNCTION_NAME" --description "restart $(date +%s)" >/dev/null
  aws lambda wait function-updated --function-name "$FUNCTION_NAME"
  call GET "/requests/$ID"; check "Baca tiket setelah restart" 200 "$CODE"
  check "Isi tiket tidak berubah" "$before" "$BODY"

  echo; echo "### 2. Keamanan"
  call GET "/requests/$ID" "" "";          check "Baca tanpa API key ditolak" 401 "$CODE"
  call DELETE "/requests/$ID" "" "salah";  check "Hapus dengan key salah ditolak" 401 "$CODE"
  call POST /requests '{"quantity":-1}';   check "Input tidak valid ditolak" 400 "$CODE"
  call GET "/requests/..%2F..%2Fetc";      check "Path traversal ditolak AWS" 400 "$CODE"
  call GET "/requests/a.b";                check "ID tidak sah ditolak aplikasi" 404 "$CODE"
  call GET /requests "" ""
  [[ "$CODE" == 200 && "$BODY" != *081234567890* ]]; check "Daftar publik menyamarkan nomor HP" 0 $?
  check "Akses langsung ke S3 ditolak" 403 \
    "$(curl -s -o /dev/null -m 20 -w '%{http_code}' "https://$BUCKET_NAME.s3.amazonaws.com/requests/$ID.json")"

  echo; echo "### 3. Gangguan: Lambda dihentikan (concurrency 0), lalu dipulihkan"
  aws lambda put-function-concurrency --function-name "$FUNCTION_NAME" --reserved-concurrent-executions 0 >/dev/null
  wait_code 429; check "API tidak tersedia" 429 "$CODE"
  aws lambda put-function-concurrency --function-name "$FUNCTION_NAME" \
    --reserved-concurrent-executions "$RESERVED_CONCURRENCY" >/dev/null
  wait_code 200; check "API pulih" 200 "$CODE"

  echo; echo "### 4. Bencana: Lambda terhapus, lalu deploy ulang"
  aws lambda delete-function --function-name "$FUNCTION_NAME" >/dev/null
  wait_code 403; check "API hilang" 403 "$CODE"
  local start=$SECONDS
  ./scripts/deploy.sh >/dev/null; check "deploy.sh berhasil" 0 $?
  API_URL=$(cat .api_url)
  wait_code 200; check "Tiket lama terbaca dari Lambda baru" 200 "$CODE"
  check "Isi tiket tidak berubah" "$before" "$BODY"
  echo "Waktu pulih: $((SECONDS - start)) detik"

  call DELETE "/requests/$ID"; check "Hapus tiket uji" 204 "$CODE"
  echo; echo "Gagal: $FAILED"
  [[ "$FAILED" == 0 ]]
}

run 2>&1 | tee "$OUT"
STATUS=${PIPESTATUS[0]}
echo "Disimpan ke $OUT"
exit "$STATUS"
