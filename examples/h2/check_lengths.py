#!/usr/bin/env python3
"""Compare ordinary GET/HEAD metadata on an owned plaintext H1/H2 listener."""
import argparse
import os
import socket
import subprocess
import time


def exchange(port, protocol, method):
    # Curl's independent protocol stack reports the HTTP version and headers.
    # Discard neither HEAD metadata nor the four-byte GET representation.
    command = [
        "curl", "--disable", "--noproxy", "*", "--silent", "--show-error",
        "--max-time", "3", protocol,
        "--include", f"http://127.0.0.1:{port}/fast",
    ]
    if method == "HEAD":
        command.append("--head")
    result = subprocess.run(command, check=True, capture_output=True, timeout=5)
    head, body = result.stdout.split(b"\r\n\r\n", 1)
    lines = head.split(b"\r\n")
    expected_version = b"HTTP/2" if protocol == "--http2-prior-knowledge" else b"HTTP/1.1"
    assert lines[0].split()[:2] == [expected_version, b"200"], lines[0]
    lengths = [line.split(b":", 1)[1].strip() for line in lines[1:]
               if line.lower().startswith(b"content-length:")]
    assert body == (b"fast" if method == "GET" else b""), (method, body)
    print(f"{expected_version.decode()} {method}: Content-Length={lengths!r}, body={body!r}")
    return lengths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--binary", default="_build/native/debug/build/examples/h2/h2.exe",
    )
    args = parser.parse_args()
    with socket.socket() as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    env = dict(os.environ, SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    with subprocess.Popen([args.binary], env=env, stdout=subprocess.DEVNULL) as server:
        try:
            deadline = time.monotonic() + 5
            while True:
                if server.poll() is not None:
                    raise RuntimeError("owned server exited")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                        break
                except OSError:
                    if time.monotonic() >= deadline:
                        raise TimeoutError("owned server did not start")
                    time.sleep(0.05)
            observed = [
                exchange(port, protocol, method)
                for protocol in ("--http1.1", "--http2-prior-knowledge")
                for method in ("GET", "HEAD")
            ]
            assert observed == [[b"4"]] * 4, observed
        finally:
            if server.poll() is None:
                server.terminate()
                try:
                    server.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=5)


if __name__ == "__main__":
    main()
