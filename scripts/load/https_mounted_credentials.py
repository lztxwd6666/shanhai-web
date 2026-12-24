#!/usr/bin/env python3
"""Verify explicit HTTPS credentials, including live replacement, on owned loopback."""

import argparse
import http.client
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile

from tls_reload_h2_session import accepts_loopback, stop, wait_until
from tls_verified_loopback import issue_server_certificate, loopback_port, make_fixtures


def check_config(binary, work, env, *, serve=False):
    args = [binary] if serve else [binary, "--check-config"]
    return subprocess.run(args, cwd=work, env=env,
                          capture_output=True, text=True, timeout=5)


def check_response(port, work, leaf):
    ctx = ssl.create_default_context(cafile=str(work / "trusted.pem"))
    ctx.hostname_checks_common_name = False
    ctx.set_alpn_protocols(["http/1.1"])
    with socket.create_connection(("127.0.0.1", port), timeout=3) as sock:
        with ctx.wrap_socket(sock, server_hostname="fixture.test") as tls:
            assert tls.selected_alpn_protocol() == "http/1.1"
            expected_der = ssl.PEM_cert_to_DER_cert(leaf.read_text())
            assert tls.getpeercert(binary_form=True) == expected_der
            tls.sendall(b"GET / HTTP/1.1\r\nHost: fixture.test\r\nConnection: close\r\n\r\n")
            with http.client.HTTPResponse(tls) as response:
                response.begin()
                assert (response.version, response.status) == (11, 200)
                assert response.read() == b"hello over TLS"


def verify(binary, work):
    make_fixtures(work)
    example = work / "server/tls/test_fixtures"
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    port = loopback_port()
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port), SHANHAI_TLS_RELOAD_MS="40")
    assert check_config(binary, work, env).returncode == 0, "implicit fixture pair failed"

    # Even with valid fallback fixtures, partial and unusable overrides stop
    # preflight and ordinary startup; never echo the configured paths.
    cert, key = str(example / "cert.pem"), str(example / "key.pem")
    for c, k in ((cert, None), (None, key), ("", key), (cert, ""), ("", ""),
                 (str(work / "missing-cert"), key)):
        overrides = {"SHANHAI_TLS_CERT": c, "SHANHAI_TLS_KEY": k}
        configured = env | {name: value for name, value in overrides.items() if value is not None}
        for serve in (False, True):
            rejected = check_config(binary, work, configured, serve=serve)
            assert rejected.returncode != 0, "invalid explicit HTTPS PEM pair was accepted"
            assert not rejected.stdout and rejected.stderr and str(work) not in rejected.stderr

    # No build tree or fixture paths are available to the deployed process.
    mount = work / "mounted credentials"
    mount.mkdir()
    first, second = mount / "first", mount / "second"
    example.rename(first)
    current = mount / "current"
    current.symlink_to(first.name, target_is_directory=True)
    env.update(SHANHAI_TLS_CERT=str(current / "cert.pem"),
               SHANHAI_TLS_KEY=str(current / "key.pem"))
    checked = check_config(binary, work, env)
    assert checked.returncode == 0 and checked.stderr == "", "explicit pair failed HTTPS preflight"
    assert checked.stdout.startswith("HTTPS configuration checked: provider=")
    assert str(work) not in checked.stdout

    log = work / "listener.log"
    with log.open("wb") as diagnostics:
        listener = subprocess.Popen([binary], cwd=work, env=env,
                                    stdout=subprocess.DEVNULL, stderr=diagnostics)
        try:
            wait_until(lambda: accepts_loopback(port), listener)
            check_response(port, work, first / "cert.pem")
            second.mkdir()
            issue_server_certificate(work, certdir=second)
            assert (first / "cert.pem").read_bytes() != (second / "cert.pem").read_bytes()
            pending = mount / "pending"
            pending.symlink_to(second.name, target_is_directory=True)
            pending.replace(current)
            wait_until(lambda: b"TLS certificate reload scope: default\n" in log.read_bytes(), listener)
            check_response(port, work, second / "cert.pem")
        finally:
            stop(listener)
    print("explicit HTTPS PEM pair: preflight, invalid-pair refusal, "
          "two verified leaves and HTTP/1.1 200 on one listener")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path,
                        default=Path("_build/native/debug/build/examples/https/https.exe"))
    binary = parser.parse_args().binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-https-mounted-") as directory:
        verify(binary, Path(directory))
