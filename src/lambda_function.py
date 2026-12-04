"""
Route (Lambda Function URL, payload format 2.0):
    POST   /requests          -> buat permintaan baru        (Create)
    GET    /requests/{id}     -> ambil satu permintaan       (Read)
    PUT    /requests/{id}     -> ubah status / detail        (Update)
    DELETE /requests/{id}     -> hapus permintaan            (Delete)
    GET    /requests          -> daftar (opsional ?status=, ?urgency=)  [bonus]

Penyimpanan: S3, satu file JSON per tiket di requests/{requestId}.json.
Semua route butuh header x-api-key, kecuali GET /requests (nomor HP disamarkan).
Role eksekusi: LabRole (batasan AWS Academy).
"""

import base64
import hmac
import json
import os
import re
import uuid
from datetime import datetime, timezone

import boto3
from botocore.exceptions import ClientError

BUCKET_NAME = os.environ.get("BUCKET_NAME", "")
API_KEY = os.environ.get("API_KEY", "")
PREFIX = "requests/"
_s3 = None


def get_s3():
    global _s3
    if _s3 is None:
        _s3 = boto3.client("s3")
    return _s3


ID_RE = re.compile(r"^[A-Za-z0-9-]{1,64}$")  # id dipakai jadi nama file di S3


def _key(request_id):
    return f"{PREFIX}{request_id}.json"


def load_item(request_id):
    if not ID_RE.match(request_id or ""):
        return None, None
    try:
        obj = get_s3().get_object(Bucket=BUCKET_NAME, Key=_key(request_id))
    except ClientError as e:
        if e.response["Error"]["Code"] == "NoSuchKey":
            return None, None
        raise
    return json.loads(obj["Body"].read()), obj["ETag"]


def save_item(item, **condition):
    get_s3().put_object(
        Bucket=BUCKET_NAME, Key=_key(item["requestId"]),
        Body=json.dumps(item, ensure_ascii=False).encode("utf-8"),
        ContentType="application/json", **condition,
    )


# --- aturan data
CATEGORIES = ("PANGAN", "AIR_BERSIH", "MEDIS", "SANDANG", "HUNIAN", "KEBERSIHAN", "LAINNYA")
URGENCIES = ("KRITIS", "TINGGI", "SEDANG", "RENDAH")
STATUSES = ("BARU", "DIPROSES", "DIKIRIM", "DITERIMA", "DIBATALKAN")

# Alur status yang sah (tiket tidak boleh "lompat mundur").
TRANSITIONS = {
    "BARU": {"DIPROSES", "DIBATALKAN"},
    "DIPROSES": {"DIKIRIM", "DIBATALKAN"},
    "DIKIRIM": {"DITERIMA"},
    "DITERIMA": set(),
    "DIBATALKAN": set(),
}

REQUIRED_ON_CREATE = ["poskoName", "location", "itemName", "category", "quantity", "unit", "urgency", "contactName", "contactPhone"]
UPDATABLE = {"itemName", "category", "quantity", "unit", "urgency", "notes", "status", "location", "contactName", "contactPhone"}
PHONE_RE = re.compile(r"^(\+62|62|0)8[0-9]{7,12}$")


class ValidationError(Exception):
    pass



# --- utilitas
def now_iso():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def response(status, body):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, ensure_ascii=False),
    }


def mask_phone(phone):
    """Data pribadi: nomor telepon disamarkan pada endpoint daftar (publik)."""
    if not phone or len(phone) < 7:
        return phone
    return phone[:4] + "*" * (len(phone) - 7) + phone[-3:]


def parse_body(event):
    raw = event.get("body") or "{}"
    try:
        if event.get("isBase64Encoded"):
            raw = base64.b64decode(raw).decode("utf-8")
        data = json.loads(raw)
    except ValueError:
        raise ValidationError("Body harus JSON yang valid.")
    if not isinstance(data, dict):
        raise ValidationError("Body harus berupa objek JSON.")
    return data


def validate_fields(data, partial=False):
    """Validasi nilai field. partial=True untuk update (hanya cek field yang dikirim)."""
    errors = []
    if not partial:
        missing = [f for f in REQUIRED_ON_CREATE if data.get(f) in (None, "")]
        if missing:
            errors.append(f"Field wajib belum diisi: {', '.join(missing)}")

    if "category" in data and data["category"] not in CATEGORIES:
        errors.append(f"category harus salah satu dari {sorted(CATEGORIES)}")
    if "urgency" in data and data["urgency"] not in URGENCIES:
        errors.append(f"urgency harus salah satu dari {sorted(URGENCIES)}")
    if "status" in data and data["status"] not in STATUSES:
        errors.append(f"status harus salah satu dari {sorted(STATUSES)}")
    if "quantity" in data:
        q = data["quantity"]
        if isinstance(q, bool) or not isinstance(q, int) or q <= 0 or q > 1_000_000:
            errors.append("quantity harus bilangan bulat 1–1.000.000")
    if "contactPhone" in data and not (isinstance(data["contactPhone"], str) and PHONE_RE.fullmatch(data["contactPhone"])):
        errors.append("contactPhone harus nomor HP Indonesia, mis. 081234567890")
    for f in ("poskoName", "location", "itemName", "unit", "contactName", "notes"):
        if f in data and (not isinstance(data[f], str) or len(data[f]) > 200):
            errors.append(f"{f} harus teks maksimal 200 karakter")
    if errors:
        raise ValidationError("; ".join(errors))



# --- handler CRUD
def create_request(event):
    data = parse_body(event)
    data = {k: v for k, v in data.items() if k in set(REQUIRED_ON_CREATE) | {"notes"}}
    validate_fields(data)
    ts = now_iso()
    item = {
        **data,
        "requestId": str(uuid.uuid4()),
        "status": "BARU",
        "createdAt": ts,
        "updatedAt": ts,
    }
    save_item(item, IfNoneMatch="*")  # jangan timpa kalau id sudah ada
    return response(201, item)


def get_request(request_id):
    item, _ = load_item(request_id)
    if not item:
        return response(404, {"message": f"Permintaan {request_id} tidak ditemukan"})
    return response(200, item)


def list_requests(event):
    qs = event.get("queryStringParameters") or {}
    s3 = get_s3()
    items = []
    # Baca semua file lalu filter di sini. Cukup untuk skala tugas.
    for page in s3.get_paginator("list_objects_v2").paginate(Bucket=BUCKET_NAME, Prefix=PREFIX):
        for obj in page.get("Contents", []):
            body = s3.get_object(Bucket=BUCKET_NAME, Key=obj["Key"])["Body"].read()
            items.append(json.loads(body))

    if qs.get("status"):
        items = [i for i in items if i.get("status") == qs["status"].upper()]
    if qs.get("urgency"):
        items = [i for i in items if i.get("urgency") == qs["urgency"].upper()]

    order = {"KRITIS": 0, "TINGGI": 1, "SEDANG": 2, "RENDAH": 3}
    items.sort(key=lambda i: (order.get(i.get("urgency"), 9), i.get("createdAt", "")))
    for i in items:
        i["contactPhone"] = mask_phone(i.get("contactPhone"))
    return response(200, {"count": len(items), "items": items})


def update_request(request_id, event):
    data = parse_body(event)
    unknown = set(data) - UPDATABLE
    if unknown:
        raise ValidationError(f"Field tidak boleh diubah: {', '.join(sorted(unknown))}")
    if not data:
        raise ValidationError("Tidak ada field yang diubah.")
    validate_fields(data, partial=True)

    current, etag = load_item(request_id)
    if not current:
        return response(404, {"message": f"Permintaan {request_id} tidak ditemukan"})

    if "status" in data and data["status"] != current["status"]:
        allowed = TRANSITIONS[current["status"]]
        if data["status"] not in allowed:
            return response(409, {
                "message": f"Transisi status {current['status']} -> {data['status']} tidak diizinkan",
                "allowed": sorted(allowed),
            })

    item = {**current, **data, "updatedAt": now_iso()}
    try:
        # Optimistic locking: gagal kalau ETag berubah (ada relawan lain yang mengubah duluan).
        save_item(item, IfMatch=etag)
    except ClientError as e:
        if e.response["Error"]["Code"] == "PreconditionFailed":
            return response(409, {"message": "Data sudah diubah pihak lain, muat ulang lalu coba lagi"})
        raise
    return response(200, item)


def delete_request(request_id):
    current, _ = load_item(request_id)
    if not current:
        return response(404, {"message": f"Permintaan {request_id} tidak ditemukan"})
    get_s3().delete_object(Bucket=BUCKET_NAME, Key=_key(request_id))
    return response(204, {})



# --- router
def resolve_route(event):
    # Function URL tidak mengirim routeKey, jadi disusun sendiri dari method + path.
    method = event.get("requestContext", {}).get("http", {}).get("method", "")
    parts = [p for p in (event.get("rawPath") or "/").split("/") if p]
    if parts == ["requests"]:
        return f"{method} /requests", None
    if len(parts) == 2 and parts[0] == "requests":
        return f"{method} /requests/{{id}}", parts[1]
    return f"{method} {event.get('rawPath')}", None


def authorized(event):
    key = (event.get("headers") or {}).get("x-api-key", "")
    return bool(API_KEY) and hmac.compare_digest(key.encode(), API_KEY.encode())


def lambda_handler(event, context):
    route, request_id = resolve_route(event)
    print(json.dumps({"route": route, "requestId": request_id}))  # -> CloudWatch Logs
    if route != "GET /requests" and not authorized(event):
        return response(401, {"message": "Header x-api-key tidak ada atau salah"})
    try:
        if route == "POST /requests":
            return create_request(event)
        if route == "GET /requests":
            return list_requests(event)
        if route == "GET /requests/{id}":
            return get_request(request_id)
        if route == "PUT /requests/{id}":
            return update_request(request_id, event)
        if route == "DELETE /requests/{id}":
            return delete_request(request_id)
        return response(404, {"message": f"Route tidak dikenal: {route}"})
    except ValidationError as e:
        return response(400, {"message": str(e)})
    except Exception as e:  # jangan bocorkan stack trace ke klien
        print(f"ERROR: {e!r}")
        return response(500, {"message": "Terjadi kesalahan internal"})
