#!/usr/bin/env python3
"""Read a full HTTP/1.1 response by Content-Length, printing length and body."""
import socket, sys

host, port = sys.argv[1], int(sys.argv[2])
path = sys.argv[3] if len(sys.argv) > 3 else "/"
s = socket.create_connection((host, port), timeout=5)
s.sendall(f"GET {path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n".encode())
data = b""
while True:
    chunk = s.recv(4096)
    if not chunk:
        break
    data += chunk
s.close()
head, _, body = data.partition(b"\r\n\r\n")
print(head.decode("latin-1"))
print(f"body bytes={len(body)} repr={body!r}")
