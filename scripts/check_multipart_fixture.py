"""Check the independent stdlib interpretation of one valid multipart fixture."""

import http.client
import sys

from email import policy
from email.parser import BytesParser

BODY = (
    '--Catalog\r\nContent-Disposition: form-data; name="title"\r\n\r\ncafé\r\n'
    '--Catalog\r\nContent-Disposition: form-data; name="file"; filename="notes.txt"\r\n'
    'Content-Type: text/plain\r\n\r\nmaps\r\n\r\n--Catalog--\r\n'
).encode("utf-8")


def main():
    headers = b"Content-Type: multipart/form-data; boundary=Catalog\r\n\r\n"
    message = BytesParser(policy=policy.default).parsebytes(headers + BODY)
    actual = [
        (part.get_param("name", header="Content-Disposition"), part.get_filename(),
         part["Content-Type"], part.get_payload(decode=True))
        for part in message.iter_parts()
    ]
    expected = [("title", None, None, "café".encode()), ("file", "notes.txt", "text/plain", b"maps\r\n")]
    if message.defects or actual != expected:
        raise SystemExit(f"Unexpected multipart fixture: {actual!r}, {message.defects!r}")
    print(f"{len(BODY)} bytes, two ordered parts; filename, media type and file CRLF preserved")


def check_live(address):
    host, sep, port = address.partition(":")
    if host != "127.0.0.1" or not sep or not port.isdecimal():
        raise SystemExit("expected an owned numeric loopback listener")
    media = "multipart/form-data; boundary=Catalog"
    unnamed = BODY.replace(b'; name="title"', b'', 1)
    long_field = BODY.replace(b"maps", b"ordinary longer attachment")
    for path in ("/buffered", "/upload"):
        post(host, port, path, media, BODY, 200, b"accepted")
        post(host, port, path, "application/x-www-form-urlencoded",
             b"title=report", 415, b"not multipart/form-data")
        post(host, port, path, media, unnamed, 400, b"part has no form field name")
        post(host, port, path, media, long_field, 413)
    # No declared length: the transport, not the part-size check, discovers the
    # 256-byte route cap in this single ordinary chunked attachment.
    large = BODY.replace(b"maps", b"Weekly notes. " * 10)
    post(host, port, "/upload", media, [large], 413,
         f"request body too large (limit 256, got {len(large)})".encode())
    print("verified buffered/streamed multipart 200/415/400/413 and exact streamed route cap")
    for path in ("/count-buffered", "/count-streamed"):
        post(host, port, path, media, BODY[:-4], 400)
        post(host, port, path, media, b"", 400)
        post(host, port, path, media, b"--Catalog--\r\n", 200, b"0")
    print("verified closing-only empty form and incomplete multipart rejection on both routes")


def post(host, port, path, content_type, payload, status, expected=None):
    connection = http.client.HTTPConnection(host, int(port), timeout=2)
    try:
        connection.request("POST", path, body=payload, headers={
            "Content-Type": content_type,
        }, encode_chunked=isinstance(payload, list))
        response = connection.getresponse()
        body = response.read(257)
        if (response.version != 11 or response.status != status
                or len(body) > 256 or (expected is not None and body != expected)):
            raise SystemExit(f"Unexpected {path} response: {response.status}, {body!r}")
    finally:
        connection.close()


if __name__ == "__main__":
    main()
    if len(sys.argv) == 3 and sys.argv[1] == "--loopback":
        check_live(sys.argv[2])
