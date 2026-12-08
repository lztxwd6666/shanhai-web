#!/usr/bin/env python3
"""End-to-end HTTP/1.1 throughput and latency against a real Shanhai server.

Dependency-free (Python stdlib only). It launches the hello example on an
ephemeral port, drives keep-alive requests at a fixed concurrency for a fixed
duration, and prints requests/sec plus p50/p99 latency per concurrency level.

What the numbers include: a closed-loop client, so a request's latency is
"queueing at this concurrency + server service time + two local socket
round-trips + this Python process's own per-request work". The last term is
not negligible — the client and the server share the machine, and the server
runs one single-threaded task per process. Treat the results as a lower bound
on server capacity, not as a vendor benchmark.

Usage:

    python3 scripts/load/bench_e2e.py --duration 3
    python3 scripts/load/bench_e2e.py --binary path/to/hello.exe --concurrency 1,8,64

Exit status is 0 only when every request completed with 200 and the server
stayed up. Any error exits nonzero and the server is terminated either way.
"""

from __future__ import annotations

import argparse
import os
import signal
import socket
import subprocess
import sys
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path

REQUEST = b"GET / HTTP/1.1\r\nHost: bench\r\nConnection: keep-alive\r\n\r\n"
STATUS_PREFIX = b"HTTP/1.1 200"


def repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


def default_binary() -> Path:
    return (
        repo_root()
        / "_build"
        / "bench_hello"
        / "native"
        / "release"
        / "build"
        / "examples"
        / "hello"
        / "hello.exe"
    )


def free_port(host: str) -> int:
    """Pick a free port. There is a small race between close and the server's
    bind; if the server loses it, `wait_for_port` fails and the run aborts with
    a clear message instead of measuring a different process."""
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind((host, 0))
        return sock.getsockname()[1]


def wait_for_port(host: str, port: int, proc: subprocess.Popen[bytes],
                  deadline_s: float = 15.0) -> None:
    end = time.monotonic() + deadline_s
    while time.monotonic() < end:
        if proc.poll() is not None:
            raise SystemExit(
                f"server exited before listening (status {proc.returncode})"
            )
        try:
            socket.create_connection((host, port), timeout=0.5).close()
            return
        except OSError:
            time.sleep(0.02)
    raise SystemExit(f"server did not listen on {host}:{port} within {deadline_s}s")


def read_response(sock: socket.socket, buf: bytearray) -> int:
    """Read one full response, keeping unconsumed bytes in `buf`.

    Returns the body length. The hello server always sends Content-Length;
    a response without one is treated as an error rather than hung on.
    """
    head_end = -1
    while head_end < 0:
        head_end = buf.find(b"\r\n\r\n")
        if head_end >= 0:
            break
        chunk = sock.recv(65536)
        if not chunk:
            raise ConnectionError("connection closed mid-response")
        buf.extend(chunk)
    head = bytes(buf[:head_end])
    first = head.split(b"\r\n", 1)[0]
    if not first.startswith(STATUS_PREFIX):
        raise ConnectionError(f"unexpected status line: {first!r}")
    content_length = None
    for line in head.split(b"\r\n")[1:]:
        name, _, value = line.partition(b":")
        if name.strip().lower() == b"content-length":
            content_length = int(value.strip())
    if content_length is None:
        raise ConnectionError("response has no Content-Length")
    body_start = head_end + 4
    while len(buf) - body_start < content_length:
        chunk = sock.recv(65536)
        if not chunk:
            raise ConnectionError("connection closed mid-body")
        buf.extend(chunk)
    del buf[: body_start + content_length]
    return content_length


@dataclass
class WorkerResult:
    count: int = 0
    latencies_ns: list[int] = field(default_factory=list)
    error: str | None = None
    started: float = 0.0
    finished: float = 0.0


def worker(host: str, port: int, duration: float, barrier: threading.Barrier,
           out: WorkerResult) -> None:
    sock: socket.socket | None = None
    try:
        barrier.wait()
        out.started = time.monotonic()
        deadline = out.started + duration
        sock = socket.create_connection((host, port), timeout=5.0)
        sock.settimeout(5.0)
        buf = bytearray()
        while True:
            now = time.monotonic()
            if now >= deadline:
                break
            t0 = time.monotonic_ns()
            sock.sendall(REQUEST)
            read_response(sock, buf)
            t1 = time.monotonic_ns()
            out.latencies_ns.append(t1 - t0)
            out.count += 1
    except Exception as exc:  # noqa: BLE001 - reported, not swallowed
        out.error = f"{type(exc).__name__}: {exc}"
    finally:
        out.finished = time.monotonic()
        if sock is not None:
            try:
                sock.close()
            except OSError:
                pass


def percentile(sorted_ns: list[int], q: float) -> int:
    """Nearest-rank percentile; no interpolation, so the value is a real sample."""
    if not sorted_ns:
        return 0
    index = int(q * (len(sorted_ns) - 1) + 0.5)
    return sorted_ns[index]


def cpu_seconds(pid: int) -> float | None:
    """CPU time (user + system) the server process has consumed so far.

    Wall-clock requests/sec on a shared machine mostly measures how often the
    scheduler runs the server, not how much work it does. CPU seconds per
    request divides out the scheduling gap: it is how long the server actually
    ran for each request it answered. `None` where `/proc` is unavailable.
    """
    try:
        with open(f"/proc/{pid}/stat") as handle:
            fields = handle.read().rsplit(")", 1)[1].split()
        # Fields after the comm: state, ppid, ... utime at index 11, stime at 12
        # (1-based field numbers 14 and 15 in proc(5)). We stripped 2 fields
        # (pid and comm), so the 0-based index is 11.
        ticks = int(fields[11]) + int(fields[12])
        return ticks / os.sysconf("SC_CLK_TCK")
    except (OSError, IndexError, ValueError):
        return None


def run_level(host: str, port: int, concurrency: int, duration: float,
              pid: int | None = None) -> dict:
    barrier = threading.Barrier(concurrency + 1)
    results = [WorkerResult() for _ in range(concurrency)]
    threads = [
        threading.Thread(
            target=worker, args=(host, port, duration, barrier, result), daemon=True
        )
        for result in results
    ]
    cpu_before = cpu_seconds(pid) if pid is not None else None
    for thread in threads:
        thread.start()
    barrier.wait()
    started = time.monotonic()
    for thread in threads:
        thread.join(timeout=duration + 30.0)
    finished = time.monotonic()
    cpu_after = cpu_seconds(pid) if pid is not None else None
    stuck = [t for t in threads if t.is_alive()]
    if stuck:
        raise SystemExit(
            f"{len(stuck)} client threads did not finish within the deadline"
        )
    errors = [r.error for r in results if r.error]
    if errors:
        raise SystemExit(f"requests failed at concurrency {concurrency}: {errors[0]}")
    latencies = sorted(ns for result in results for ns in result.latencies_ns)
    total = len(latencies)
    elapsed = max(result.finished for result in results) - started
    if total == 0 or elapsed <= 0:
        raise SystemExit(f"no responses completed at concurrency {concurrency}")
    counts = [result.count for result in results]
    if min(counts) == 0:
        raise SystemExit(
            f"a worker completed zero requests at concurrency {concurrency}: {counts}"
        )
    return {
        "concurrency": concurrency,
        "requests": total,
        "rps": total / elapsed,
        "p50_ms": percentile(latencies, 0.50) / 1e6,
        "p99_ms": percentile(latencies, 0.99) / 1e6,
        "min_count": min(counts),
        "max_count": max(counts),
        "cpu_ms": None
        if cpu_before is None or cpu_after is None
        else (cpu_after - cpu_before) * 1000.0 / total,
    }


def terminate(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is not None:
        return
    proc.terminate()
    try:
        proc.wait(timeout=5.0)
    except subprocess.TimeoutExpired:
        proc.kill()
        try:
            proc.wait(timeout=5.0)
        except subprocess.TimeoutExpired:
            print("warning: server ignored SIGKILL", file=sys.stderr)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", default=str(default_binary()),
                        help="path to the hello server executable")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0, help="0 picks a free port")
    parser.add_argument("--duration", type=float, default=3.0,
                        help="seconds of load per concurrency level")
    parser.add_argument("--concurrency", default="1,8,64",
                        help="comma-separated list of concurrency levels")
    args = parser.parse_args()

    binary = Path(args.binary)
    if not binary.is_file():
        raise SystemExit(
            f"server binary not found: {binary}\n"
            "build it with: moon build examples/hello --target native --release "
            "--target-dir _build/bench_hello"
        )

    port = args.port or free_port(args.host)
    levels = [int(part) for part in args.concurrency.split(",") if part]

    env = dict(os.environ)
    env.update(
        {
            "SHANHAI_HOST": args.host,
            "SHANHAI_PORT": str(port),
            # Keep the process alive for the whole sweep; a 15 s idle timeout
            # would otherwise close connections between levels.
            "SHANHAI_IDLE_TIMEOUT_MS": "120000",
            "SHANHAI_MAX_CONNECTIONS": "5000",
        }
    )

    def on_signal(signum: int, _frame: object) -> None:
        raise SystemExit(f"interrupted by signal {signum}")

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    proc = subprocess.Popen(
        [str(binary)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE
    )
    exit_code = 0
    try:
        wait_for_port(args.host, port, proc)
        print(
            f"binary={binary} host={args.host} port={port} "
            f"duration={args.duration}s request={REQUEST!r}"
        )
        print(
            f"{'conc':>5} {'requests':>10} {'req/s':>12} {'p50 ms':>9} "
            f"{'p99 ms':>9} {'cpu ms/req':>11} {'per-worker min/max':>18}"
        )
        for concurrency in levels:
            row = run_level(
                args.host, port, concurrency, args.duration, pid=proc.pid
            )
            cpu = "n/a" if row["cpu_ms"] is None else f"{row['cpu_ms']:.3f}"
            print(
                f"{row['concurrency']:>5} {row['requests']:>10} {row['rps']:>12,.0f} "
                f"{row['p50_ms']:>9.3f} {row['p99_ms']:>9.3f} {cpu:>11} "
                f"{str(row['min_count']) + '/' + str(row['max_count']):>18}"
            )
            if proc.poll() is not None:
                raise SystemExit(
                    f"server died during concurrency {concurrency} "
                    f"(status {proc.returncode})"
                )
    except SystemExit as exc:
        stderr = b""
        if proc.poll() is not None and proc.stderr is not None:
            stderr = proc.stderr.read() or b""
        if stderr:
            print(stderr.decode("utf-8", "replace"), file=sys.stderr)
        if exc.code not in (0, None):
            print(f"FAIL: {exc.code}", file=sys.stderr)
        exit_code = exc.code if isinstance(exc.code, int) else 1
    finally:
        terminate(proc)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
