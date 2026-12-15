#!/usr/bin/env python3
"""HTTP/2 multiplexing: a slow stream must not block a fast one.

Sends two HEADERS frames back to back on one connection. Stream 1's handler
sleeps; stream 3's is instant. If dispatch were serial, stream 3's response
could only arrive after stream 1's. Then hold one upload open while another
finishes and a streaming echo returns its first bytes on the same connection.
"""
import argparse
import os, socket, subprocess, sys, time
import h2.config, h2.connection, h2.events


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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", default="_build/h2conc/native/release/build/examples/h2/h2.exe")
    args = parser.parse_args()
    port = free_port()
    env = dict(os.environ, SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    server = subprocess.Popen(
        [args.binary],
        env=env, stdout=subprocess.DEVNULL,
    )
    sock = None
    try:
        wait(port)
        cfg = h2.config.H2Configuration(client_side=True, header_encoding="utf-8")
        conn = h2.connection.H2Connection(config=cfg)
        sock = socket.create_connection(("127.0.0.1", port), timeout=5)
        conn.initiate_connection(); sock.sendall(conn.data_to_send())

        def send(stream_id, path):
            conn.send_headers(stream_id, [
                (":method", "GET"), (":scheme", "http"),
                (":authority", f"127.0.0.1:{port}"), (":path", path),
            ], end_stream=True)

        send(1, "/slow")
        send(3, "/fast")
        sock.sendall(conn.data_to_send())

        order = []
        bodies = {}
        statuses = {}
        informationals = {}

        def receive_until(done):
            deadline = time.monotonic() + 5
            while not done():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError(f"streams did not finish: {order}")
                sock.settimeout(remaining)
                data = sock.recv(65535)
                if not data:
                    raise RuntimeError("connection closed before expected response")
                for ev in conn.receive_data(data):
                    if isinstance(ev, h2.events.ResponseReceived):
                        statuses[ev.stream_id] = dict(ev.headers)[":status"]
                    elif isinstance(ev, h2.events.InformationalResponseReceived):
                        informationals.setdefault(ev.stream_id, []).append(dict(ev.headers)[":status"])
                    elif isinstance(ev, h2.events.DataReceived):
                        bodies[ev.stream_id] = bodies.get(ev.stream_id, b"") + ev.data
                        conn.acknowledge_received_data(ev.flow_controlled_length, ev.stream_id)
                    elif isinstance(ev, h2.events.StreamEnded):
                        order.append(ev.stream_id)
                    elif isinstance(ev, (h2.events.StreamReset, h2.events.ConnectionTerminated)):
                        raise RuntimeError(f"unexpected HTTP/2 event: {ev}")
                sock.sendall(conn.data_to_send())

        receive_until(lambda: len(order) >= 2)
        print("completion order:", order, "bodies:", {k: v[:20] for k, v in bodies.items()})
        if order[:2] != [3, 1]:
            print(f"FAIL: fast stream should finish first, got {order}", file=sys.stderr)
            return 1
        if bodies.get(1) != b"slow" or bodies.get(3) != b"fast":
            print("FAIL: body mismatch", file=sys.stderr)
            return 1
        def upload(stream_id, path, length):
            conn.send_headers(stream_id, [
                (":method", "POST"), (":scheme", "http"),
                (":authority", f"127.0.0.1:{port}"), (":path", path),
                ("content-length", str(length)),
            ])

        upload(5, "/echo", 6)
        conn.send_data(5, b"abc")
        upload(7, "/echo", 5)
        conn.send_data(7, b"hello", end_stream=True)
        upload(9, "/duplex", 6)
        conn.send_data(9, b"one")
        sock.sendall(conn.data_to_send())
        # No END_STREAM on 5 or 9 until both the other buffered response
        # and the first streamed bytes have arrived. Never rely on sleeps.
        receive_until(lambda: 7 in order and len(bodies.get(9, b"")) >= 3)
        if 5 in order or 9 in order or bodies[9] != b"one":
            raise RuntimeError("incorrect response before upload completion")
        conn.send_data(9, b"two")
        conn.send_headers(9, [("x-parts", "2")], end_stream=True)
        conn.send_data(5, b"def", end_stream=True)
        sock.sendall(conn.data_to_send())
        receive_until(lambda: 5 in order and 9 in order)
        expected = {5: b"abcdef", 7: b"hello", 9: b"onetwo"}
        for stream_id, body in expected.items():
            if statuses.get(stream_id) != "200" or bodies.get(stream_id) != body:
                raise RuntimeError(f"unexpected response on stream {stream_id}")
        for stream_id, body, with_length in [(11, b"ready", True), (13, b"ready", False)]:
            fields = [
                (":method", "POST"), (":scheme", "http"),
                (":authority", f"127.0.0.1:{port}"), (":path", "/echo"),
                ("expect", "100-continue"),
            ]
            if with_length:
                fields.append(("content-length", str(len(body))))
            conn.send_headers(stream_id, fields)
            sock.sendall(conn.data_to_send())
            # Wait for the interim response before sending an ordinary body.
            receive_until(lambda: stream_id in informationals or stream_id in order)
            if informationals.get(stream_id) != ["100"] or stream_id in order:
                raise RuntimeError(f"server did not permit the upload on stream {stream_id}")
            conn.send_data(stream_id, body, end_stream=True)
            sock.sendall(conn.data_to_send())
            receive_until(lambda: stream_id in order)
            if statuses.get(stream_id) != "200" or bodies.get(stream_id) != body:
                raise RuntimeError(f"unexpected continued response on stream {stream_id}")
        print("http2 concurrency: ok (handlers, interleaved uploads, duplex, trailers, 100 Continue)")
        return 0
    finally:
        if sock is not None:
            sock.close()
        if server.poll() is None:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=5)


if __name__ == "__main__":
    raise SystemExit(main())
