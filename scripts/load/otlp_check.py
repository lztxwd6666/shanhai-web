#!/usr/bin/env python3
"""Validate the Shanhai OTLP/HTTP metrics payload.

Starts a tiny HTTP server that accepts POST /v1/metrics, runs a Shanhai binary
that exports to it, and checks the received body against the OTLP JSON shape:
`resourceMetrics[*].scopeMetrics[*].metrics[*]` with each metric carrying one of
`sum`/`gauge`/`histogram`, 64-bit fields as strings, and bucket counts matching
bounds + 1.
"""
import http.server, json, os, socket, subprocess, sys, threading

received = []


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/v1/metrics":
            self.send_response(404); self.end_headers(); return
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length)
        received.append((self.headers.get("Content-Type"), body))
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b"{}")

    def log_message(self, *_):
        pass


def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close()
    return p


def validate(doc):
    errors = []
    rm = doc.get("resourceMetrics")
    if not isinstance(rm, list) or not rm:
        return ["resourceMetrics missing"]
    for r in rm:
        attrs = r.get("resource", {}).get("attributes", [])
        keys = {a.get("key") for a in attrs}
        if "service.name" not in keys:
            errors.append("service.name attribute missing")
        sm = r.get("scopeMetrics")
        if not isinstance(sm, list) or not sm:
            errors.append("scopeMetrics missing"); continue
        for scope in sm:
            for m in scope.get("metrics", []):
                kind = [k for k in ("sum", "gauge", "histogram") if k in m]
                if len(kind) != 1:
                    errors.append(f"metric {m.get('name')} has kinds {kind}")
                    continue
                body = m[kind[0]]
                for dp in body.get("dataPoints", []):
                    if "timeUnixNano" in dp and not isinstance(dp["timeUnixNano"], str):
                        errors.append(f"{m.get('name')}: timeUnixNano is not a string")
                    if kind[0] == "sum" and not isinstance(dp.get("asInt"), str):
                        errors.append(f"{m.get('name')}: asInt is not a string")
                    if kind[0] == "histogram":
                        bc = dp.get("bucketCounts", [])
                        eb = dp.get("explicitBounds", [])
                        if len(bc) != len(eb) + 1:
                            errors.append(
                                f"{m.get('name')}: buckets {len(bc)} vs bounds {len(eb)}"
                            )
                        if "count" in dp and not isinstance(dp["count"], str):
                            errors.append(f"{m.get('name')}: count is not a string")
    return errors


def main():
    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    endpoint = f"http://127.0.0.1:{port}/v1/metrics"

    env = dict(os.environ, SHANHAI_OTLP_ENDPOINT=endpoint)
    proc = subprocess.run(
        ["_build/otlp_probe/native/release/build/scripts/otlp_probe/otlp_probe.exe"],
        env=env, capture_output=True, timeout=30,
    )
    server.shutdown()
    if proc.returncode != 0:
        print(proc.stderr.decode(), file=sys.stderr)
        print("probe failed", file=sys.stderr)
        return 1
    if not received:
        print("collector received nothing", file=sys.stderr)
        return 1
    content_type, body = received[0]
    print(f"content-type: {content_type}, {len(body)} bytes")
    print("first 200:", body[:200])
    doc = json.loads(body)
    errors = validate(doc)
    if errors:
        for e in errors:
            print(f"FAIL: {e}", file=sys.stderr)
        return 1
    print("otlp payload: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
