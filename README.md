# SiagaBantu 🆘

API tiket permintaan bantuan logistik untuk posko bencana. Dibangun serverless di AWS (Track C: Lambda Function URL + Lambda + S3).

> Desain awal memakai API Gateway + DynamoDB, tetapi sandbox AWS Academy menolak `dynamodb:CreateTable` dan API Gateway tidak termasuk layanan yang diizinkan. Bukti ada di [`docs/evidence/deploy-attempt-20261126.txt`](docs/evidence/deploy-attempt-20261126.txt); uji kelayakan desain pengganti ada di [`docs/evidence/probe-fallback-20261126.txt`](docs/evidence/probe-fallback-20261126.txt).

Saat banjir atau longsor, posko sering mengumumkan kebutuhannya lewat grup WhatsApp yang bercampur, sehingga permintaan tercecer, dobel, atau tidak jelas statusnya. SiagaBantu mengubah setiap kebutuhan ("200 nasi bungkus, KRITIS, Posko Kampung Melayu") menjadi tiket dengan status yang bisa dilacak: `BARU > DIPROSES > DIKIRIM > DITERIMA`. Pengguna utamanya adalah petugas posko, relawan logistik, dan donatur.

![Arsitektur](docs/architecture.png)

## Arsitektur singkat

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

## Endpoint

| # | Method | Path | Fungsi | Sukses |
|---|---|---|---|---|
| C | `POST` | `/requests` | Buat tiket baru (status otomatis `BARU`) | 201 |
| R | `GET` | `/requests/{id}` | Ambil satu tiket | 200 |
| U | `PUT` | `/requests/{id}` | Ubah status/detail (validasi alur status) | 200 |
| D | `DELETE` | `/requests/{id}` | Hapus tiket | 204 |
| + | `GET` | `/requests?status=&urgency=` | Daftar, diurutkan dari paling mendesak | 200 |

Kode error: `400` input tidak valid, `404` tidak ditemukan, `409` transisi status tidak sah atau data sudah diubah relawan lain (optimistic locking).

Contoh:
```bash
curl -X POST "$API_URL/requests" -H 'Content-Type: application/json' -d '{
  "poskoName":"Posko Banjir Kampung Melayu","location":"Jatinegara, Jakarta Timur",
  "itemName":"Nasi bungkus","category":"PANGAN","quantity":200,"unit":"bungkus",
  "urgency":"KRITIS","contactName":"Pak Budi","contactPhone":"081212345678"}'
```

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
- Akses publik hanya lewat Function URL (resource-based policy `lambda:InvokeFunctionUrl` dengan auth type `NONE`). Bucket S3 tetap privat; klien tidak pernah mengakses S3 langsung.
- Pengaman kredit: reserved concurrency 5, jadi lonjakan request ditolak dengan HTTP 429.
- API masih publik tanpa autentikasi (cukup untuk tahap ini). Rencana berikutnya: Amazon Cognito / JWT authorizer, dengan peran **posko** dan **relawan**.
- Nomor HP disamarkan pada endpoint daftar.
- `GET /requests` membaca semua objek di `requests/` lalu memfilter di Lambda. Ini wajar untuk skala tugas; untuk skala besar dibutuhkan database dengan indeks (mis. DynamoDB dengan GSI `status-createdAt` bila diizinkan).
- Optimistic locking memakai ETag S3 (`If-Match`); tiket baru ditulis dengan `If-None-Match: *` agar tidak menimpa.
