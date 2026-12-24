#!/usr/bin/env python3
"""Observe two ordinary GET paths of the SQLite isolation example, one at a time."""
import argparse
from contextlib import closing
from datetime import datetime, timezone
import http.client
import json
from pathlib import Path
import sqlite3
import statistics
import sys
import tempfile
import time

from hello_latency_smoke import provenance

EXAMPLE = Path(__file__).resolve().parents[2] / "examples/sqlite_isolated_write"
sys.path.insert(0, str(EXAMPLE))
from receipt_check import snapshot
from verify import serving

PAIRS = 8
SPACING_NS = 50_000_000
ROUTES = {
    "availability": ("/availability", b"available", False),
    "receipt": ("/reservations/observed-1", b"reserved observed-1 1", True),
}


def pair_order(index):
    return ("availability", "receipt") if index % 2 == 0 else ("receipt", "availability")


def exchange(client, original, method, path, expected, no_store):
    if original is None or client.sock is not original:
        raise RuntimeError("original socket was lost before request")
    start = time.monotonic_ns()
    client.request(method, path)
    with client.getresponse() as response:
        body = response.read(len(expected) + 1)
        elapsed = time.monotonic_ns() - start
        if (response.status != 200 or response.version != 11 or response.will_close
                or client.sock is not original or body != expected
                or response.getheader("Content-Length") != str(len(expected))
                or (no_store and response.getheader("Cache-Control") != "no-store")):
            raise RuntimeError(f"unexpected response to {method} {path} or changed socket")
    return start, elapsed


def paced_read(client, original, route, previous):
    target = previous + SPACING_NS
    while (remaining := target - time.monotonic_ns()) > 0:
        time.sleep(remaining / 1_000_000_000)
    start, elapsed = exchange(client, original, "GET", *ROUTES[route])
    if start < target:
        raise RuntimeError("request starts too close together")
    return start, elapsed


def summarize(pairs):
    def ms(values):
        return {key: round(fn(values) / 1_000_000, 6)
                for key, fn in [("median", statistics.median), ("min", min), ("max", max)]}
    control = [row["availability_ns"] for row in pairs]
    receipt = [row["receipt_ns"] for row in pairs]
    return {"availability": ms(control), "receipt": ms(receipt),
            "receipt_minus_availability": ms([r - c for r, c in zip(receipt, control)])}


def measure(client, database):
    client.connect()
    original = client.sock
    path, body, guard = ROUTES["receipt"]
    previous, _ = exchange(client, original, "POST", path + "/1", body, guard)
    expected = (2, [("observed-1", 1)])
    if snapshot(database) != expected:
        raise RuntimeError("seed reservation was not committed")
    gaps, pairs = [], []
    for name in pair_order(0):  # Untimed warm-up on the same socket.
        start, _ = paced_read(client, original, name, previous)
        gaps.append(start - previous)
        previous = start
    for index in range(PAIRS):
        order = pair_order(index)
        pair = {"first": order[0]}
        for name in order:
            start, pair[name + "_ns"] = paced_read(client, original, name, previous)
            gaps.append(start - previous)
            previous = start
        pairs.append(pair)
    if snapshot(database) != expected:
        raise RuntimeError("timed reads changed the stock or receipt")
    return {"pairs": pairs, "summary_ms": summarize(pairs),
            "start_spacing_ns": SPACING_NS, "min_observed_spacing_ns": min(gaps),
            "sessions": 1, "warmup_gets": 2}


def observe(executable):
    info = provenance(executable)
    with tempfile.TemporaryDirectory(prefix="shanhai-receipt-timing-") as directory:
        database = Path(directory).resolve() / "receipt.sqlite"
        with closing(sqlite3.connect(database)) as db, db:
            db.executescript((EXAMPLE / "schema.sql").read_text(encoding="utf-8"))
            # Capture the actual child driver's SQLite version during the seed
            # write only. The timed receipt calls execute ordinary reads.
            db.executescript("""
                CREATE TABLE probe_engine(version TEXT NOT NULL);
                CREATE TRIGGER probe_seed_version AFTER INSERT ON receipts BEGIN
                    INSERT INTO probe_engine VALUES (sqlite_version());
                END;
            """)
        with serving(executable, database) as (address, _):
            host, raw_port = address.rsplit(":", 1)
            if host != "127.0.0.1":
                raise RuntimeError("expected an owned IPv4 loopback listener")
            with closing(http.client.HTTPConnection(host, int(raw_port), timeout=2)) as client:
                result = measure(client, database)
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
            rows = db.execute("SELECT version FROM probe_engine").fetchall()
            if len(rows) != 1 or not rows[0][0]:
                raise RuntimeError("missing seed worker SQLite version")
            info["sqlite_seed_worker"] = rows[0][0]
    info["sqlite_harness"] = sqlite3.sqlite_version
    return {**result, "provenance": info, "timestamp_utc": datetime.now(timezone.utc).isoformat()}


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("executable", type=Path, help="native release sqlite_isolated_write binary")
    print(json.dumps(observe(args.parse_args().executable.resolve(strict=True)), indent=2))
