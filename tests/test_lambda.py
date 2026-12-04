"""
Unit test lokal. S3 disimulasikan pakai moto, event meniru Lambda Function URL.
"""
import json
import os
import sys

import boto3
import pytest
from moto import mock_aws

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src"))
os.environ.setdefault("AWS_DEFAULT_REGION", "us-east-1")
os.environ.setdefault("AWS_ACCESS_KEY_ID", "test")
os.environ.setdefault("AWS_SECRET_ACCESS_KEY", "test")

import lambda_function as lf  # noqa: E402

BUCKET = "siagabantu-test-bucket"
KEY = "kunci-test"
SAMPLE = {
    "poskoName": "Posko Banjir Kampung Melayu",
    "location": "Jatinegara, Jakarta Timur",
    "itemName": "Nasi bungkus",
    "category": "PANGAN",
    "quantity": 200,
    "unit": "bungkus",
    "urgency": "KRITIS",
    "contactName": "Bu Rina",
    "contactPhone": "081234567890",
}


@pytest.fixture(autouse=True)
def bucket():
    with mock_aws():
        s3 = boto3.client("s3", region_name="us-east-1")
        s3.create_bucket(Bucket=BUCKET)
        lf.BUCKET_NAME, lf._s3, lf.API_KEY = BUCKET, s3, KEY
        yield s3
        lf._s3 = None


def call(method, path, body=None, qs=None, key=KEY):
    ev = {"rawPath": path, "requestContext": {"http": {"method": method}},
          "headers": {"x-api-key": key} if key else {},
          "queryStringParameters": qs, "body": json.dumps(body) if body is not None else None}
    res = lf.lambda_handler(ev, None)
    return res["statusCode"], json.loads(res["body"])


def test_full_crud_flow(bucket):
    code, created = call("POST", "/requests", SAMPLE)
    assert code == 201 and created["status"] == "BARU"
    rid = created["requestId"]
    assert bucket.head_object(Bucket=BUCKET, Key=f"requests/{rid}.json")

    code, got = call("GET", f"/requests/{rid}")
    assert code == 200 and got["itemName"] == "Nasi bungkus"

    code, upd = call("PUT", f"/requests/{rid}", {"status": "DIPROSES", "notes": "Dapur umum RW 05"})
    assert code == 200 and upd["status"] == "DIPROSES" and upd["poskoName"] == SAMPLE["poskoName"]

    code, _ = call("DELETE", f"/requests/{rid}/")  # trailing slash tetap dikenali
    assert code == 204
    code, _ = call("GET", f"/requests/{rid}")
    assert code == 404


def test_validation_errors():
    code, body = call("POST", "/requests", {**SAMPLE, "quantity": -5, "urgency": "PANIK"})
    assert code == 400 and "quantity" in body["message"] and "urgency" in body["message"]
    code, body = call("POST", "/requests", {"poskoName": "X"})
    assert code == 400 and "wajib" in body["message"]
    code, _ = call("POST", "/requests", {**SAMPLE, "contactPhone": "12345"})
    assert code == 400


def test_client_cannot_set_status_or_id_on_create():
    code, created = call("POST", "/requests", {**SAMPLE, "status": "DITERIMA", "requestId": "hack"})
    assert code == 201 and created["status"] == "BARU" and created["requestId"] != "hack"


def test_invalid_status_transition():
    _, created = call("POST", "/requests", SAMPLE)
    code, body = call("PUT", f"/requests/{created['requestId']}", {"status": "DITERIMA"})
    assert code == 409 and body["allowed"] == ["DIBATALKAN", "DIPROSES"]


def test_update_rejects_unknown_fields_and_missing_item():
    _, created = call("POST", "/requests", SAMPLE)
    code, _ = call("PUT", f"/requests/{created['requestId']}", {"createdAt": "x"})
    assert code == 400
    code, _ = call("PUT", "/requests/tidak-ada", {"notes": "x"})
    assert code == 404
    code, _ = call("DELETE", "/requests/tidak-ada")
    assert code == 404


def test_concurrent_update_is_rejected(monkeypatch):
    _, created = call("POST", "/requests", SAMPLE)
    rid = created["requestId"]
    real_load = lf.load_item

    def stale_load(request_id):  # relawan lain menyimpan duluan
        item, etag = real_load(request_id)
        lf.save_item({**item, "notes": "diubah relawan lain"})
        return item, etag

    monkeypatch.setattr(lf, "load_item", stale_load)
    code, body = call("PUT", f"/requests/{rid}", {"notes": "versi saya"})
    assert code == 409 and "diubah pihak lain" in body["message"]


def test_list_sorted_by_urgency_and_masks_phone():
    call("POST", "/requests", {**SAMPLE, "urgency": "RENDAH", "itemName": "Sabun"})
    call("POST", "/requests", {**SAMPLE, "urgency": "KRITIS", "itemName": "Air mineral"})
    code, body = call("GET", "/requests")
    assert code == 200 and body["count"] == 2
    assert body["items"][0]["urgency"] == "KRITIS"
    assert "*" in body["items"][0]["contactPhone"]
    code, body = call("GET", "/requests", qs={"urgency": "rendah"})
    assert body["count"] == 1


def test_bad_json_unknown_route_and_unsafe_id():
    ev = {"rawPath": "/requests", "requestContext": {"http": {"method": "POST"}},
          "headers": {"x-api-key": KEY}, "body": "{bukan json"}
    assert lf.lambda_handler(ev, None)["statusCode"] == 400
    assert lf.lambda_handler({**ev, "body": "/w==", "isBase64Encoded": True}, None)["statusCode"] == 400
    assert call("PATCH", "/x")[0] == 404
    assert call("GET", "/requests/..%2F..%2Fetc")[0] == 404
    assert call("GET", "/requests/a/b")[0] == 404


def test_wrong_types_are_rejected_and_list_keeps_working():
    for bad in ({"category": ["PANGAN"]}, {"contactPhone": 6281234567890}, {"urgency": {}}):
        assert call("POST", "/requests", {**SAMPLE, **bad})[0] == 400
    assert call("GET", "/requests") == (200, {"count": 0, "items": []})


def test_api_key_required_except_for_public_list(monkeypatch):
    _, created = call("POST", "/requests", SAMPLE)
    path = f"/requests/{created['requestId']}"
    for key in (None, "salah"):
        assert call("POST", "/requests", SAMPLE, key=key)[0] == 401
        assert call("GET", path, key=key)[0] == 401
        assert call("PUT", path, {"notes": "x"}, key=key)[0] == 401
        assert call("DELETE", path, key=key)[0] == 401
    assert call("GET", "/requests", key=None)[1]["count"] == 1
    monkeypatch.setattr(lf, "API_KEY", "")  # lupa diset: tolak, jangan terbuka
    assert call("GET", path, key="")[0] == 401
