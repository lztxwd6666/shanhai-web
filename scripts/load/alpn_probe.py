#!/usr/bin/env python3
"""Probe ALPN on a running Shanhai TLS server with openssl s_client."""
import os, socket, subprocess, sys, time

BIN = "_build/dbg/https/native/release/build/examples/https/https.exe"
sock = socket.socket()
sock.bind(("127.0.0.1", 0))
port = sock.getsockname()[1]
sock.close()

env = dict(os.environ, SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
server = subprocess.Popen([BIN], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
try:
    for _ in range(200):
        try:
            socket.create_connection(("127.0.0.1", port), timeout=0.5).close()
            break
        except OSError:
            time.sleep(0.05)
    result = subprocess.run(
        ["openssl", "s_client", "-connect", f"127.0.0.1:{port}", "-alpn", "h2,http/1.1"],
        input=b"", capture_output=True, timeout=10,
    )
    text = (result.stdout + result.stderr).decode("latin-1")
    for line in text.splitlines():
        if "ALPN" in line or "Protocol" in line:
            print(line)
finally:
    server.terminate()
    server.wait(timeout=5)
    err = server.stderr.read().decode("latin-1")
    if err:
        print("--- server stderr ---")
        print(err)
