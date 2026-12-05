#!/usr/bin/env python3
"""Exercise examples/storage: PUT then GET through the route factory.

Uses a temporary storage directory that is removed afterwards, so the working
tree stays clean.
"""
import os, shutil, socket, subprocess, sys, tempfile, time

BIN = "_build/storage_example/native/release/build/examples/storage/storage.exe"


def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
    return p


def wait(port):
    for _ in range(200):
        try:
            socket.create_connection(("127.0.0.1", port), timeout=0.5).close(); return
        except OSError:
            time.sleep(0.05)
    raise SystemExit("server did not start")


def main():
    tmp = tempfile.mkdtemp(prefix="shanhai-storage-")
    port = free_port()
    env = dict(os.environ, SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port),
               SHANHAI_STORAGE_DIR=tmp)
    server = subprocess.Popen([BIN], env=env, stdout=subprocess.DEVNULL)
    try:
        wait(port)
        import http.client
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        conn.request("PUT", "/files/hello.txt", body=b"hello storage")
        r = conn.getresponse(); r.read()
        if r.status != 204:
            raise SystemExit(f"PUT status {r.status}")
        conn.request("GET", "/files/hello.txt")
        r = conn.getresponse(); body = r.read()
        if r.status != 200 or body != b"hello storage":
            raise SystemExit(f"GET {r.status} {body!r}")
        conn.request("GET", "/files/absent.txt")
        r = conn.getresponse(); r.read()
        if r.status != 404:
            raise SystemExit(f"absent GET {r.status}")
        print("storage example: ok")
    finally:
        server.kill()
        server.wait(timeout=5)
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
