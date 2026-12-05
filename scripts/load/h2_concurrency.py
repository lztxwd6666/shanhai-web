#!/usr/bin/env python3
"""HTTP/2 multiplexing: a slow stream must not block a fast one.

Sends two HEADERS frames back to back on one connection. Stream 1's handler
sleeps; stream 3's is instant. If dispatch were serial, stream 3's response
could only arrive after stream 1's. The assertion is on arrival order.
"""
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
    port = free_port()
    env = dict(os.environ, SHANHAI_HOST="127.0.0.1", SHANHAI_PORT=str(port))
    server = subprocess.Popen(
        ["_build/h2conc/native/release/build/examples/h2/h2.exe"],
        env=env, stdout=subprocess.DEVNULL,
    )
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
        deadline = time.time() + 5
        while len(order) < 2 and time.time() < deadline:
            data = sock.recv(65535)
            if not data:
                break
            for ev in conn.receive_data(data):
                if isinstance(ev, h2.events.ResponseReceived):
                    pass
                elif isinstance(ev, h2.events.DataReceived):
                    bodies[ev.stream_id] = bodies.get(ev.stream_id, b"") + ev.data
                    conn.acknowledge_received_data(ev.flow_controlled_length, ev.stream_id)
                elif isinstance(ev, h2.events.StreamEnded):
                    order.append(ev.stream_id)
            sock.sendall(conn.data_to_send())
        sock.close()
        print("completion order:", order, "bodies:", {k: v[:20] for k, v in bodies.items()})
        if order[:2] != [3, 1]:
            print(f"FAIL: fast stream should finish first, got {order}", file=sys.stderr)
            return 1
        if bodies.get(1) != b"slow" or bodies.get(3) != b"fast":
            print("FAIL: body mismatch", file=sys.stderr)
            return 1
        print("http2 concurrency: ok")
        return 0
    finally:
        server.kill(); server.wait(timeout=5)


if __name__ == "__main__":
    raise SystemExit(main())
