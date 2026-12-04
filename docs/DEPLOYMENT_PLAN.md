# Rencana Deployment SiagaBantu (Track C)

## 1. Lingkungan
| Item | Nilai |
|---|---|
| Akun | AWS Academy Sandbox Environment (sesi terbatas, kredit terbatas, resource bisa hilang saat di-reset) |
| Region | `us-east-1` |
| IAM | `LabRole` atau role bawaan lain (tidak bisa membuat role baru) |
| Alat | AWS CloudShell (AWS CLI v2, Python 3, Git, curl); terminal bawaan lab memakai CLI lama tanpa region default |
| Layanan | Lambda + Function URL, S3, CloudWatch Logs (`dynamodb:CreateTable` ditolak) |
| Kredensial | Otomatis di CloudShell (sesi console lab) |

## 2. Urutan langkah
| # | Langkah | Perintah | Bukti yang diambil |
|---|---|---|---|
| 0 | Unit test lokal | `pytest -q` | output test (10 passed) |
| 1 | Start sandbox, buka Console → CloudShell `us-east-1`, `git clone` repo | - | screenshot sandbox aktif + saldo kredit |
| 2 | Cek konektivitas | `./scripts/check-connectivity.sh` | `docs/evidence/connectivity-*.txt` + screenshot |
| 3 | Deploy | `./scripts/deploy.sh` | output terminal (ARN bucket, ARN Lambda, Function URL) |
| 4 | Verifikasi di Console | - | screenshot bucket S3, Lambda (tab *Configuration → Permissions* menampilkan LabRole, *Function URL*, *Concurrency*) |
| 5 | Uji end-to-end | `./scripts/test-api.sh` | `docs/evidence/api-test-*.txt` |
| 5b | Uji persistensi, keamanan, pemulihan | `./scripts/test-resilience.sh` | `docs/evidence/resilience-test-*.txt` |
| 6 | Cek data & log | Console S3 folder `requests/`, CloudWatch log stream | screenshot |
| 7 | Commit bukti | `git add docs/evidence && git commit` | riwayat commit |
| 8 | Teardown (setelah dinilai) | `./scripts/teardown.sh` | - |

## 3. Estimasi biaya (skala tugas: ±1.000 request)
| Layanan | Harga acuan (us-east-1) | Perkiraan |
|---|---|---|
| Lambda Function URL | tanpa biaya tambahan (dihitung sebagai invocation Lambda) | $0 |
| Lambda 128 MB | ±$0,20 per 1 juta request + durasi | < $0,01 |
| S3 Standard | ±$0,005/1.000 PUT/LIST, ±$0,0004/1.000 GET + $0,023/GB-bulan | < $0,01 |
| CloudWatch Logs | ±$0,50/GB ingest | < $0,01 |
| **Total** | | **≈ $0 (jauh di bawah $1)** |

Tidak ada biaya per jam saat sistem tidak dipakai. Harga di atas bersifat indikatif.

## 4. Pengaman kredit
- S3 bayar per request, data hanya beberapa KB
- Reserved concurrency Lambda = 5: lonjakan request ditolak (HTTP 429), bukan ditagih
- Retensi log 7 hari
- Tanpa VPC, NAT Gateway, EC2, maupun RDS
- `teardown.sh` menghapus semua resource sekaligus

## 5. Risiko & mitigasi
| Risiko | Mitigasi |
|---|---|
| Kredensial sesi kedaluwarsa saat deploy | Skrip idempotent: salin kredensial baru lalu jalankan ulang |
| `LabRole` tidak punya izin tertentu | Sudah diuji: `scripts/probe-fallback.sh` (S3, Lambda, Function URL, concurrency) |
| Daftar tiket lambat bila data besar | Wajar untuk skala tugas; pindah ke database berindeks bila diizinkan |
| Runtime `python3.12` tidak tersedia | Ganti `RUNTIME` di `scripts/config.sh` (misal `python3.11`) |
| API publik disalahgunakan | API key + reserved concurrency; Cognito/JWT di tahap berikutnya |

## 6. Checklist bukti (Deliverable 4)
- [x] Screenshot sandbox aktif + sisa kredit: `sandbox-20261126-1-lab-active.jpg` (lab aktif, timer 2:01), `sandbox-20261126-2-billing-cost.jpg` (Billing month-to-date $0.00). Halaman sandbox ini tidak menampilkan saldo kredit.
- [x] Bukti akses & penolakan layanan (`cloudshell-access-check-*`, `deploy-attempt-*`, `probe-fallback-*`)
- [x] `connectivity-*.txt` (STS identity, LabRole, akses S3/Lambda): `connectivity-20261126-065730.txt` + 3 screenshot
- [x] Screenshot bucket S3 (privat): `console-20261126-6-s3-block-public-access.jpg`
- [x] Screenshot Lambda + role LabRole + env `BUCKET_NAME` + Function URL + concurrency 5: `console-20261126-1..5-lambda-*.jpg`
- [x] `api-test-*.txt` (201, 200, 200, 409, 400, 200, 204, 404): `api-test-20261204-081315.txt` (versi dengan API key)
- [x] Screenshot objek `requests/*.json` di S3: `console-20261126-7-s3-requests-object.jpg`
- [x] Screenshot CloudWatch log stream: `console-20261126-8/9-cloudwatch-*.jpg`
- [x] Uji persistensi, keamanan, dan pemulihan: `resilience-test-20261204-081456.txt` + 2 screenshot
- [x] Deploy versi akhir dan retensi log 7 hari: `deploy-20261204.txt`
