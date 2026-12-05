#!/usr/bin/env python3
"""Create the test bucket on the local MinIO if it is missing.

Uses only the standard library: an unsigned PUT against the MinIO admin API is
not available, so this creates the bucket with an authenticated PUT to
``/<bucket>`` signed with SigV4. Keeping it here means the live S3 tests do not
depend on the ``mc`` client being installed inside the container.
"""
import datetime
import hashlib
import hmac
import http.client
import os
import sys
import urllib.parse


def sign(key, msg):
    return hmac.new(key, msg.encode(), hashlib.sha256).digest()


def signing_key(secret, date, region, service):
    k = sign(("AWS4" + secret).encode(), date)
    k = sign(k, region)
    k = sign(k, service)
    return sign(k, "aws4_request")


def main():
    endpoint = os.environ.get("SHANHAI_S3_ENDPOINT", "http://127.0.0.1:9000")
    bucket = os.environ.get("SHANHAI_S3_BUCKET", "shanhai-test")
    access = os.environ.get("SHANHAI_S3_ACCESS", "minio-local-access")
    secret = os.environ.get("SHANHAI_S3_SECRET", "minio-local-secret-change-me")
    region = "us-east-1"

    parsed = urllib.parse.urlparse(endpoint)
    conn = http.client.HTTPConnection(parsed.hostname, parsed.port or 80, timeout=5)
    now = datetime.datetime.now(datetime.timezone.utc)
    amz_date = now.strftime("%Y%m%dT%H%M%SZ")
    date = now.strftime("%Y%m%d")
    payload_hash = hashlib.sha256(b"").hexdigest()
    host = parsed.netloc

    canonical_headers = (
        f"host:{host}\n"
        f"x-amz-content-sha256:{payload_hash}\n"
        f"x-amz-date:{amz_date}\n"
    )
    signed_headers = "host;x-amz-content-sha256;x-amz-date"
    canonical_request = (
        f"PUT\n/{bucket}\n\n{canonical_headers}\n{signed_headers}\n{payload_hash}"
    )
    scope = f"{date}/{region}/s3/aws4_request"
    string_to_sign = (
        "AWS4-HMAC-SHA256\n"
        f"{amz_date}\n{scope}\n"
        + hashlib.sha256(canonical_request.encode()).hexdigest()
    )
    signature = hmac.new(
        signing_key(secret, date, region, "s3"),
        string_to_sign.encode(),
        hashlib.sha256,
    ).hexdigest()
    authorization = (
        f"AWS4-HMAC-SHA256 Credential={access}/{scope}, "
        f"SignedHeaders={signed_headers}, Signature={signature}"
    )
    headers = {
        "Host": host,
        "x-amz-content-sha256": payload_hash,
        "x-amz-date": amz_date,
        "Authorization": authorization,
        "Content-Length": "0",
    }
    conn.request("PUT", f"/{bucket}", body=b"", headers=headers)
    response = conn.getresponse()
    body = response.read()
    # 200 created, 409 already exists / owned by you.
    if response.status in (200, 409):
        print(f"bucket {bucket} ready ({response.status})")
        return 0
    print(f"failed: {response.status} {body[:200]!r}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
