"""Check independent stdlib interpretation of valid multipart fixtures."""

import http.client
import sys

from email import policy
from email.parser import BytesParser

BODY = (
    '--Catalog\r\nContent-Disposition: form-data; name="title"\r\n\r\ncafé\r\n'
    '--Catalog\r\nContent-Disposition: form-data; name="file"; filename="notes.txt"\r\n'
    'Content-Type: text/plain\r\n\r\nmaps\r\n\r\n--Catalog--\r\n'
).encode("utf-8")


LITERAL_BODY = BODY.replace(b"maps\r\n\r\n--Catalog--", b"maps--Catalog\r\n\r\n--Catalog--")

QUOTED_BODY = BODY.replace(b'filename="notes.txt"', br'filename="Field \"Notes\".txt"')
QUOTED_FILENAME = 'Field "Notes".txt'

PREAMBLE_BODY = b"Upload uses --Catalog\r\n" + BODY


def check_mime(body, file, filename="notes.txt"):
    headers = b"Content-Type: multipart/form-data; boundary=Catalog\r\n\r\n"
    message = BytesParser(policy=policy.default).parsebytes(headers + body)
    actual = [
        (part.get_param("name", header="Content-Disposition"), part.get_filename(),
         part["Content-Type"], part.get_payload(decode=True))
        for part in message.iter_parts()
    ]
    expected = [("title", None, None, "café".encode()), ("file", filename, "text/plain", file)]
    if message.defects or actual != expected:
        raise SystemExit(f"Unexpected multipart fixture: {actual!r}, {message.defects!r}")
    print(f"{len(body)} bytes, two ordered parts; filename, media type and exact file bytes preserved")


def main():
    check_mime(BODY, b"maps\r\n")


def check_literal_live(address, *, include_original=False):
    host, sep, port = address.partition(":")
    if host != "127.0.0.1" or not sep or not port.isdecimal():
        raise SystemExit("expected an owned numeric loopback listener")
    check_mime(LITERAL_BODY, b"maps--Catalog\r\n")
    media = "multipart/form-data; boundary=Catalog"
    if include_original:
        for path in ("/buffered", "/upload"):
            post(host, port, path, media, BODY, 200, b"accepted")
    for path in ("/literal-buffered", "/literal-streamed"):
        post(host, port, path, media, LITERAL_BODY, 200, b"accepted")
    print("buffered and streamed HTTP multipart keep the literal midline boundary token and trailing file CRLF")


def check_quoted_live(address):
    host, sep, port = address.partition(":")
    if host != "127.0.0.1" or not sep or not port.isdecimal():
        raise SystemExit("expected an owned numeric loopback listener")
    check_mime(QUOTED_BODY, b"maps\r\n", QUOTED_FILENAME)
    media = "multipart/form-data; boundary=Catalog"
    for path in ("/quoted-buffered", "/quoted-streamed"):
        post(host, port, path, media, QUOTED_BODY, 200, b"accepted")
    print(f"buffered and streamed HTTP multipart preserve display name {QUOTED_FILENAME!r}")


def check_preamble_live(address):
    host, sep, port = address.partition(":")
    if host != "127.0.0.1" or not sep or not port.isdecimal():
        raise SystemExit("expected an owned numeric loopback listener")
    check_mime(PREAMBLE_BODY, b"maps\r\n")
    media = "multipart/form-data; boundary=Catalog"
    for path in ("/buffered", "/upload"):
        post(host, port, path, media, PREAMBLE_BODY, 200, b"accepted")
    print("buffered and streamed HTTP multipart ignore ordinary preamble text")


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
    check_literal_live(address)
    check_preamble_live(address)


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
    elif len(sys.argv) == 3 and sys.argv[1] == "--literal-loopback":
        check_literal_live(sys.argv[2], include_original=True)
    elif len(sys.argv) == 3 and sys.argv[1] == "--quoted-loopback":
        check_quoted_live(sys.argv[2])
    elif len(sys.argv) == 3 and sys.argv[1] == "--preamble-loopback":
        check_preamble_live(sys.argv[2])
