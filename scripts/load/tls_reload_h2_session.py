"""Verify a live mTLS HTTP/2 session during certificate reload or graceful shutdown."""

import argparse
import os
from pathlib import Path
import signal
import socket
import subprocess
import tempfile
import time

from tls_verified_loopback import (
    issue_alt_certificate, issue_server_certificate, loopback_port, make_client_fixtures, make_fixtures,
)


def wait_until(probe, *processes, timeout=8):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for process in processes:
            if process.poll() is not None:
                raise RuntimeError(f"fixture process exited with status {process.returncode}")
        if probe():
            return
        time.sleep(0.025)
    raise RuntimeError("fixture did not reach its expected state")


def accepts_loopback(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.5):
            return True
    except ConnectionRefusedError:
        return False


def stop(process):
    if process.poll() is None:
        process.terminate()
        try:
            process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=3)


def verify_startup_rejections(binary, work, env, port):
    # A valid numeric address is not proof that serving can bind it.
    # While this fixture owns the port, the operator's ordinary startup
    # must report a failure, not a successful process exit.
    busy = subprocess.run([binary], cwd=work, env=env, capture_output=True,
                          text=True, timeout=5)
    assert busy.returncode == 1, f"occupied listener: exit {busy.returncode}"
    assert busy.stdout == "" and f"cannot bind 127.0.0.1:{port}" in busy.stderr
    # Invalid input must fail *before* binding in both modes. Preflight
    # reports only its stage; normal startup keeps its operator diagnostic.
    for setting, value, stage, detail in (
        ("SHANHAI_PORT", "0", "server configuration", "SHANHAI_PORT must be between"),
        ("SHANHAI_HOST", "not-a-numeric-address", "TCP listener", "bad listen address"),
        ("SHANHAI_SNI_NAME", "", "SNI configuration", "bad SNI host"),
        ("SHANHAI_MTLS_CA", str(work / "absent-ca.pem"), "client verification",
         "cannot enable client verification"),
    ):
        changed = env | {setting: value}
        for args in (["--check-config"], []):
            rejected = subprocess.run([binary, *args], cwd=work, env=changed,
                                      capture_output=True, text=True, timeout=5)
            assert rejected.returncode == 1, f"{setting} {args}: exit {rejected.returncode}"
            assert rejected.stdout == "" and str(work) not in rejected.stderr
            if args:
                assert rejected.stderr == f"HTTPS configuration check failed: {stage}\n"
            else:
                assert detail in rejected.stderr, rejected.stderr


def verify_sni_settings(binary, work, env):
    names = ("SHANHAI_SNI_NAME", "SHANHAI_SNI_CERT", "SHANHAI_SNI_KEY")
    no_sni = {key: value for key, value in env.items() if key not in names}
    default_only = subprocess.run([binary, "--check-config"], cwd=work, env=no_sni,
                                  capture_output=True, text=True, check=True, timeout=5)
    assert default_only.stdout.endswith("; h2=true; sni=false; mtls=true\n")
    assert not default_only.stderr
    # Each nonempty proper subset describes an incomplete SNI deployment.
    # The occupied port proves normal startup rejects this before binding.
    name, cert, key = names
    for present in ((cert, key), (cert,), (key,), (name,), (name, cert), (name, key)):
        partial = no_sni | {setting: env[setting] for setting in present}
        for args in (["--check-config"], []):
            refused = subprocess.run([binary, *args], cwd=work, env=partial,
                                     capture_output=True, text=True, timeout=5)
            expected = ("HTTPS configuration check failed: SNI configuration" if args else
                        "set SHANHAI_SNI_NAME, SHANHAI_SNI_CERT and SHANHAI_SNI_KEY together")
            assert refused.returncode == 1, f"incomplete SNI {present} {args}: {refused.returncode}"
            assert not refused.stdout and refused.stderr == expected + "\n", refused.stderr


def verify_preflight(binary, work):
    make_fixtures(work)
    make_client_fixtures(work)
    issue_alt_certificate(work)
    certdir = work / "server/tls/test_fixtures"
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_MTLS_CA=str(work / "other.pem"),
               SHANHAI_SNI_NAME="alt.fixture.test",
               SHANHAI_SNI_CERT=str(certdir / "alt_cert.pem"),
               SHANHAI_SNI_KEY=str(certdir / "alt_key.pem"),
               SHANHAI_TLS_RELOAD_MS="100")
    # Keep an owned loopback listener on the configured port during the dry run.
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as reserved:
        reserved.bind(("127.0.0.1", 0))
        reserved.listen(1)
        port = reserved.getsockname()[1]
        env["SHANHAI_PORT"] = str(port)
        checked = subprocess.run([binary, "--check-config"], cwd=work, env=env,
                                 check=True, capture_output=True, text=True, timeout=5)
        assert checked.stdout.startswith("HTTPS configuration checked: provider=")
        assert checked.stdout.endswith("; h2=true; sni=true; mtls=true\n")
        assert checked.stdout.count("\n") == 1 and checked.stderr == ""
        assert str(work) not in checked.stdout and "alt.fixture.test" not in checked.stdout
        verify_startup_rejections(binary, work, env, port)
        verify_sni_settings(binary, work, env)
    # Now serve the same configuration and independently check both names and
    # negotiated protocols using the disposable trusted client certificate.
    with (work / "preflight-listener.log").open("wb") as diagnostics:
        server = subprocess.Popen([binary], cwd=work, env=env,
                                  stdout=subprocess.DEVNULL, stderr=diagnostics)
        try:
            wait_until(lambda: accepts_loopback(port), server)
            for name in ("fixture.test", "alt.fixture.test"):
                for protocol, version in (("--http1.1", "1.1"), ("--http2", "2")):
                    received = subprocess.run(
                        ["curl", "--disable", "--noproxy", "*", "--silent", "--show-error",
                         "--max-time", "3", protocol, "--cacert", str(work / "trusted.pem"),
                         "--cert", str(work / "member.pem"), "--key", str(work / "member.key"),
                         "--resolve", f"{name}:{port}:127.0.0.1",
                         "--write-out", "\n%{http_version} %{http_code}",
                         f"https://{name}:{port}/"],
                        cwd=work, capture_output=True, text=True, check=True, timeout=5,
                    )
                    assert received.stdout == f"hello over TLS\n{version} 200"
            assert server.poll() is None
        finally:
            stop(server)
    print("HTTPS startup: invalid settings and occupied listener rejected; non-binding preflight "
          "and independent mTLS/SNI requests verified over HTTP/1.1 and HTTP/2")


def verify(binary, work, *, mode="default"):
    make_fixtures(work)
    make_client_fixtures(work)
    port = loopback_port()
    env = {k: v for k, v in os.environ.items() if not k.startswith("SHANHAI_")}
    env.update(SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port),
               SHANHAI_TLS_RELOAD_MS="100", SHANHAI_MTLS_CA=str(work / "other.pem"))
    rotate = issue_server_certificate
    if mode in ("sni", "sni-tls12", "both"):
        certdir = work / "server/tls/test_fixtures"
        issue_alt_certificate(work)
        env.update(SHANHAI_SNI_NAME="alt.fixture.test",
                   SHANHAI_SNI_CERT=str(certdir / "alt_cert.pem"),
                   SHANHAI_SNI_KEY=str(certdir / "alt_key.pem"))
        rotate = issue_alt_certificate
    if mode == "both":
        # Prepare the second generation before starting the listener.
        # Replacing one symlink publishes both complete pairs together.
        initial = certdir.with_name("generation-one")
        final = certdir.with_name("generation-two")
        certdir.rename(initial)
        certdir.symlink_to(initial.name, target_is_directory=True)
        final.mkdir()
        issue_server_certificate(work, certdir=final)
        issue_alt_certificate(work, certdir=final)

        def rotate(_work):
            pending = certdir.with_name("next-generation")
            pending.symlink_to(final.name, target_is_directory=True)
            pending.replace(certdir)

    active = mode == "shutdown-active"
    shutdown = mode in ("shutdown", "shutdown-active")
    if shutdown:
        env.pop("SHANHAI_TLS_RELOAD_MS")
        env["SHANHAI_SHUTDOWN_TIMEOUT_MS"] = "3000" if active else "1500"
    if active:
        env["SHANHAI_HTTPS_TEST_DRAIN_RELEASE"] = str(work / "h2-release")
    log = work / "listener.log"
    client_script = Path(__file__).with_suffix(".cjs").resolve()
    with log.open("wb") as diagnostics:
        server = subprocess.Popen([binary], cwd=work, env=env,
                                  stdout=subprocess.DEVNULL, stderr=diagnostics)
        try:
            wait_until(lambda: accepts_loopback(port), server)
            client = subprocess.Popen(["node", client_script, str(port), mode], cwd=work,
                                      stdin=subprocess.PIPE)
            try:
                if active:
                    wait_until(lambda: b"HTTPS example drain handler dispatched\n" in log.read_bytes(),
                               server, client)
                else:
                    wait_until(lambda: (work / "first-h2-ready").exists(), server, client)
                if shutdown:
                    server.terminate()
                    if active:
                        wait_until(lambda: (work / "h2-goaway-observed").exists(),
                                   server, client, timeout=2)
                        (work / "h2-release").touch()
                    client_status = client.wait(timeout=8)
                    server_status = server.wait(timeout=5)
                    # Peer-observed GOAWAY, not the process status alone, proves
                    # the peer saw a graceful HTTP/2 shutdown.
                    if client_status or server_status not in (0, -signal.SIGTERM):
                        raise RuntimeError(
                            f"HTTPS/2 shutdown status: client {client_status}, server {server_status}\n"
                            + log.read_text(encoding="utf-8", errors="replace")
                        )
                    if not (work / "h2-goaway-verified").exists():
                        raise RuntimeError("independent peer did not verify graceful GOAWAY")
                    return
                log_offset = log.stat().st_size
                rotate(work)
                scope = {"both": b"both", "sni": b"alternate",
                         "sni-tls12": b"alternate"}.get(mode, b"default")
                expected = b"TLS certificate reload scope: " + scope + b"\n"
                wait_until(lambda: expected in log.read_bytes()[log_offset:], server, client)
                print(f"verified HTTPS reload diagnostic scope: {scope.decode()}")
                client.communicate(b"reload\n", timeout=8)
                if client.returncode or server.poll() is not None:
                    raise RuntimeError("established mTLS HTTP/2 reload verification failed")
            finally:
                stop(client)
        finally:
            stop(server)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path,
                        default=Path("_build/native/debug/build/examples/https/https.exe"))
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--sni-only", dest="mode", action="store_const", const="sni",
                       help="rotate only the alternate SNI leaf")
    modes.add_argument("--sni-tls12", dest="mode", action="store_const", const="sni-tls12",
                       help="verify alternate SNI leaf rotation on TLS 1.2 sessions")
    modes.add_argument("--shutdown", dest="mode", action="store_const", const="shutdown",
                       help="observe graceful GOAWAY on an idle verified TLS 1.3 session")
    modes.add_argument("--shutdown-active", dest="mode", action="store_const",
                       const="shutdown-active",
                       help="verify one dispatched GET completes after graceful GOAWAY")
    modes.add_argument("--both", dest="mode", action="store_const", const="both",
                       help="publish both complete certificate pairs in one generation")
    modes.add_argument("--preflight", dest="mode", action="store_const", const="preflight",
                       help="verify no-bind configuration check and same-config live requests")
    parser.set_defaults(mode="default")
    args = parser.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="shanhai-mtls-h2-reload-") as directory:
        if args.mode == "preflight":
            verify_preflight(binary, Path(directory))
        else:
            verify(binary, Path(directory), mode=args.mode)


if __name__ == "__main__":
    main()
