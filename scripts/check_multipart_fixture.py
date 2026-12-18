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
    connection = http.client.HTTPConnection(host, int(port), timeout=2)
    try:
        connection.request("POST", "/upload", body=BODY, headers={
            "Content-Type": "multipart/form-data; boundary=Catalog",
        })
        response = connection.getresponse()
        body = response.read(9)
        if (response.version, response.status, body) != (11, 200, b"accepted"):
            raise SystemExit(f"Unexpected upload response: {response.status}, {body!r}")
    finally:
        connection.close()
    print("verified multipart POST over owned IPv4 loopback")


if __name__ == "__main__":
    main()
    if len(sys.argv) == 3 and sys.argv[1] == "--loopback":
        check_live(sys.argv[2])
