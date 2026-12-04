# SiagaBantu 🆘

API tiket permintaan bantuan logistik untuk posko bencana. Dibangun serverless di AWS (Track C: Lambda Function URL + Lambda + S3).

> Desain awal memakai API Gateway + DynamoDB, tetapi sandbox AWS Academy menolak `dynamodb:CreateTable`. Penyimpanan dipindah ke S3, dan endpoint disederhanakan ke Lambda Function URL. Bukti ada di [`docs/evidence/deploy-attempt-20261126.txt`](docs/evidence/deploy-attempt-20261126.txt); uji kelayakan desain pengganti ada di [`docs/evidence/probe-fallback-20261126.txt`](docs/evidence/probe-fallback-20261126.txt).

Saat banjir atau longsor, posko sering mengumumkan kebutuhannya lewat grup WhatsApp yang bercampur, sehingga permintaan tercecer, dobel, atau tidak jelas statusnya. SiagaBantu mengubah setiap kebutuhan ("200 nasi bungkus, KRITIS, Posko Kampung Melayu") menjadi tiket dengan status yang bisa dilacak: `BARU > DIPROSES > DIKIRIM > DITERIMA`. Pengguna utamanya adalah petugas posko, relawan logistik, dan donatur.

![Arsitektur](docs/architecture.png)

## Arsitektur akhir (as-built)

| Komponen | Peran | Catatan sandbox |
|---|---|---|
| Lambda Function URL | Endpoint HTTPS publik + CORS; routing dilakukan di Lambda | Reserved concurrency 5 (kelebihan → 429) |
| Lambda `siagabantu-requests-handler` | Logika CRUD, validasi, alur status | Execution role **LabRole** |
| S3 `siagabantu-requests-<akun>` | Satu objek JSON per tiket: `requests/{requestId}.json` | Bucket privat |
| CloudWatch Logs | Log tiap invocation | Retensi 7 hari |

## Entitas: `Request`

| Field | Tipe | Keterangan |
|---|---|---|
| `requestId` | string (UUID) | ID unik, dibuat server; juga nama objek S3 |
| `poskoName`, `location` | string | Nama & lokasi posko |
| `itemName` | string | Barang yang dibutuhkan |
| `category` | enum | `PANGAN, AIR_BERSIH, MEDIS, SANDANG, HUNIAN, KEBERSIHAN, LAINNYA` |
| `quantity`, `unit` | int, string | Mis. 200 `bungkus` |
| `urgency` | enum | `KRITIS, TINGGI, SEDANG, RENDAH` |
| `contactName`, `contactPhone` | string | Penanggung jawab (HP disamarkan di daftar) |
| `status` | enum | `BARU, DIPROSES, DIKIRIM, DITERIMA, DIBATALKAN` |
| `notes` | string | Opsional |
| `createdAt`, `updatedAt` | ISO-8601 | Dibuat server |

## Alasan desain

| Pilihan | Kelebihan | Konsekuensi |
|---|---|---|
| Lambda, bukan EC2 | Tidak ada biaya saat idle, tidak ada server yang dirawat | Request pertama lebih lambat (cold start) |
| S3, bukan DynamoDB | Diizinkan di sandbox, data terpisah dari Lambda sehingga tetap ada saat Lambda terhapus | Daftar tiket membaca semua file, jadi melambat jika data besar |
| Function URL, bukan API Gateway | Lebih sedikit komponen, tanpa biaya tambahan | Routing, API key, dan pembatasan diurus sendiri |

## Endpoint

Semua endpoint butuh header `x-api-key`, kecuali daftar (`GET /requests`) yang publik dengan nomor HP disamarkan.

| # | Method | Path | Fungsi | Sukses |
|---|---|---|---|---|
| C | `POST` | `/requests` | Buat tiket baru (status otomatis `BARU`) | 201 |
| R | `GET` | `/requests/{id}` | Ambil satu tiket | 200 |
| U | `PUT` | `/requests/{id}` | Ubah status/detail (validasi alur status) | 200 |
| D | `DELETE` | `/requests/{id}` | Hapus tiket | 204 |
| + | `GET` | `/requests?status=&urgency=` | Daftar, diurutkan dari paling mendesak | 200 |

Kode error: `400` input tidak valid, `401` API key tidak ada atau salah, `404` tidak ditemukan, `409` transisi status tidak sah atau data sudah diubah relawan lain (optimistic locking).

Contoh:
```bash
curl -X POST "$API_URL/requests" -H "x-api-key: $API_KEY" -H 'Content-Type: application/json' -d '{
  "poskoName":"Posko Banjir Kampung Melayu","location":"Jatinegara, Jakarta Timur",
  "itemName":"Nasi bungkus","category":"PANGAN","quantity":200,"unit":"bungkus",
  "urgency":"KRITIS","contactName":"Pak Budi","contactPhone":"081212345678"}'
```

## Deployment

Jalankan di AWS CloudShell (region `us-east-1`):

```bash
git clone https://github.com/debertjamie/siagabantu.git && cd siagabantu
./scripts/deploy.sh            # S3, Lambda, Function URL, API key
./scripts/test-api.sh          # uji semua endpoint
./scripts/test-resilience.sh   # uji persistensi, keamanan, dan pemulihan
```

URL API tersimpan di `.api_url` dan API key di `.api_key`. Keduanya tidak ikut di-commit.

Unit test lokal: `pip install -r requirements-dev.txt`, lalu `pytest -q`.

## Cleanup

```bash
./scripts/teardown.sh          # ketik 'ya' untuk menghapus Lambda, log, dan bucket beserta isinya
```

## Pengujian

| Yang diuji | Cara | Bukti |
|---|---|---|
| Logika dan validasi | `pytest -q` | `tests/test_lambda.py` |
| Semua endpoint | `test-api.sh` | `docs/evidence/api-test-*.txt` |
| Persistensi setelah Lambda restart | `test-resilience.sh` bagian 1 | `docs/evidence/resilience-test-*.txt` |
| API key, input berbahaya, akses S3 langsung | `test-resilience.sh` bagian 2 | sama |
| Lambda dihentikan lalu pulih | `test-resilience.sh` bagian 3 | sama |
| Lambda terhapus, deploy ulang, data tetap ada | `test-resilience.sh` bagian 4 | sama |

## Struktur repo

```
siagabantu/
├── src/
│   └── lambda_function.py       # handler Lambda (router + CRUD)
├── tests/
│   └── test_lambda.py           # unit test lokal
├── scripts/
│   ├── config.sh                # nama resource dan region
│   ├── check-connectivity.sh    # verifikasi kredensial dan akses layanan -> docs/evidence/
│   ├── deploy.sh                # buat/perbarui bucket S3, Lambda, Function URL (idempotent)
│   ├── probe-fallback.sh        # uji izin sandbox untuk desain S3 + Function URL
│   ├── test-api.sh              # uji end-to-end semua endpoint -> docs/evidence/
│   ├── test-resilience.sh       # uji persistensi, keamanan, dan failure/recovery
│   └── teardown.sh              # hapus semua resource (hemat kredit)
├── docs/
│   ├── architecture.svg / .png  # diagram arsitektur
│   ├── DEPLOYMENT_PLAN.md       # rencana deployment
│   └── evidence/                # output bukti dari script
├── requirements-dev.txt         # dependensi untuk test lokal
└── README.md
```

## Keamanan & batasan

- Sandbox AWS Academy tidak mengizinkan membuat IAM role, jadi Lambda memakai `LabRole` (atau role bawaan lain yang terdeteksi). Untuk produksi, ganti dengan role least-privilege yang hanya punya izin `s3:GetObject/PutObject/DeleteObject` pada `arn:aws:s3:::<bucket>/requests/*` dan `s3:ListBucket` pada bucket ini, ditambah `logs:CreateLogStream/PutLogEvents`.
- Akses publik hanya lewat Function URL (auth type `NONE`), lalu Lambda memeriksa `x-api-key`. Kalau key belum diset, request ditolak. Bucket S3 tetap privat; klien tidak pernah mengakses S3 langsung.
- Pengaman kredit: reserved concurrency 5, jadi lonjakan request ditolak dengan HTTP 429.
- Satu API key dipakai bersama, jadi belum ada pembedaan pengguna. Key tersimpan sebagai environment variable Lambda. Rencana berikutnya: Amazon Cognito / JWT authorizer, dengan peran **posko** dan **relawan**.
- Nomor HP disamarkan pada endpoint daftar.
- `GET /requests` membaca semua objek di `requests/` lalu memfilter di Lambda. Ini wajar untuk skala tugas; untuk skala besar dibutuhkan database dengan indeks (mis. DynamoDB dengan GSI `status-createdAt` bila diizinkan).
- Optimistic locking memakai ETag S3 (`If-Match`); tiket baru ditulis dengan `If-None-Match: *` agar tidak menimpa.
