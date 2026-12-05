#!/usr/bin/env python3
"""Send one raw HTTP/1.1 request and print the response status line + body."""
import socket, sys

host, port = sys.argv[1], int(sys.argv[2])
method, path = sys.argv[3], sys.argv[4]
body = sys.argv[5].encode() if len(sys.argv) > 5 else b""
req = (
    f"{method} {path} HTTP/1.1\r\nHost: x\r\nContent-Length: {len(body)}\r\n"
    f"Connection: close\r\n\r\n"
).encode() + body
s = socket.create_connection((host, port), timeout=5)
s.sendall(req)
data = b""
while True:
    chunk = s.recv(4096)
    if not chunk:
        break
    data += chunk
s.close()
print(data.decode("latin-1"))
