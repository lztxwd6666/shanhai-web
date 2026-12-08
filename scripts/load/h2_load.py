#!/usr/bin/env python3
"""HTTP/2 cleartext (h2c) load generator.

Opens N connections, each running M requests with at most W streams in flight,
and prints throughput. Dependency-free except for `h2` (hyper-h2), which the
CI http2 job already installs.

Usage: python3 scripts/load/h2_load.py [port] [connections] [requests/conn] [in-flight]

Run against examples/hello with `moon build examples/hello --target native
--release` and `SHANHAI_PORT=<port> ./_build/.../examples/hello`.
"""

import socket
import sys
import threading
import time

import h2.config
import h2.connection
import h2.events

HOST = "127.0.0.1"
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 18893
CONNS = int(sys.argv[2]) if len(sys.argv) > 2 else 4
REQUESTS = int(sys.argv[3]) if len(sys.argv) > 3 else 500
IN_FLIGHT = int(sys.argv[4]) if len(sys.argv) > 4 else 20


class Stats:
    def __init__(self):
        self.done = 0
        self.errors = 0
        self.lock = threading.Lock()

    def add(self, done, errors):
        with self.lock:
            self.done += done
            self.errors += errors


STATS = Stats()


def run_conn():
    done = 0
    errors = 0
    try:
        sock = socket.create_connection((HOST, PORT), timeout=10)
        sock.settimeout(10)
        conn = h2.connection.H2Connection(
            config=h2.config.H2Configuration(client_side=True)
        )
        conn.initiate_connection()
        sock.sendall(conn.data_to_send())
        opened = 0
        while done < REQUESTS:
            while opened - done < IN_FLIGHT and opened < REQUESTS:
                sid = conn.get_next_available_stream_id()
                conn.send_headers(
                    sid,
                    [
                        (b":method", b"GET"),
                        (b":scheme", b"http"),
                        (b":path", b"/"),
                        (b":authority", HOST),
                    ],
                    end_stream=True,
                )
                opened += 1
                sock.sendall(conn.data_to_send())
            data = sock.recv(65535)
            if not data:
                break
            for event in conn.receive_data(data):
                if isinstance(event, h2.events.DataReceived):
                    conn.acknowledge_received_data(
                        event.flow_controlled_length, event.stream_id
                    )
                elif isinstance(event, h2.events.StreamEnded):
                    done += 1
                elif isinstance(event, h2.events.StreamReset):
                    errors += 1
                    done += 1
            sock.sendall(conn.data_to_send())
        sock.close()
    except Exception:
        errors += 1
    STATS.add(done, errors)


def main():
    t0 = time.time()
    threads = [threading.Thread(target=run_conn) for _ in range(CONNS)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    elapsed = time.time() - t0
    total = STATS.done
    print(
        f"conns={CONNS} requests/conn={REQUESTS} in_flight={IN_FLIGHT} "
        f"completed={total} errors={STATS.errors} elapsed={elapsed:.3f}s"
    )
    if total == 0:
        print("throughput=0 req/s")
        return 1
    print(f"throughput={total / elapsed:.0f} req/s")
    return 0 if STATS.errors == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
