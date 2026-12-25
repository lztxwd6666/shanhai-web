#!/usr/bin/env python3
"""Validate the Shanhai OTLP/HTTP metrics and traces payloads.

Starts a tiny HTTP server that accepts `POST /v1/metrics` and
`POST /v1/traces`, runs a Shanhai binary that exports to both, and checks each
received body against the OTLP JSON shape:

- metrics: `resourceMetrics[*].scopeMetrics[*].metrics[*]` with one of
  `sum`/`gauge`/`histogram`, 64-bit fields as strings, and bucket counts
  matching bounds + 1. The probe includes a signed histogram whose positive
  net total must not be exported as a cumulative sum.
- traces: `resourceSpans[*].scopeSpans[*].spans[*]` with 32/16-character
  lowercase hex ids, nanosecond timestamps and integer attributes as strings,
  numeric kind/status, and at least one child span carrying `parentSpanId`.

Both signals must arrive and validate before the script succeeds.
"""
import argparse, http.server, json, os, re, subprocess, sys, threading

SIGNALS = {"/v1/metrics": "metrics", "/v1/traces": "traces"}
received = {name: [] for name in SIGNALS.values()}

HEX32 = re.compile(r"[0-9a-f]{32}")
HEX16 = re.compile(r"[0-9a-f]{16}")


class Handler(http.server.BaseHTTPRequestHandler):
    reports = False

    def do_POST(self):
        name = SIGNALS.get(self.path)
        if name is None:
            self.send_response(404)
            self.end_headers()
            return
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length)
        received[name].append((self.headers.get("Content-Type"), body))
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        if self.reports:
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            self.wfile.write(b"1\r\n{\r\n1\r\n}\r\n0\r\n\r\n")
        else:
            self.end_headers()
            self.wfile.write(b"{}")

    def log_message(self, *_):
        pass


def validate_metrics(doc, *, require_temperature=False):
    errors = []
    rm = doc.get("resourceMetrics")
    if not isinstance(rm, list) or not rm:
        return ["resourceMetrics missing"]
    temperature = []
    for r in rm:
        attrs = r.get("resource", {}).get("attributes", [])
        keys = {a.get("key") for a in attrs}
        if "service.name" not in keys:
            errors.append("service.name attribute missing")
        sm = r.get("scopeMetrics")
        if not isinstance(sm, list) or not sm:
            errors.append("scopeMetrics missing")
            continue
        for scope in sm:
            for m in scope.get("metrics", []):
                kind = [k for k in ("sum", "gauge", "histogram") if k in m]
                if len(kind) != 1:
                    errors.append(f"metric {m.get('name')} has kinds {kind}")
                    continue
                body = m[kind[0]]
                if require_temperature and m.get("name") == "shanhai_temperature" and kind[0] == "histogram":
                    temperature.extend(body.get("dataPoints", []))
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
    if require_temperature:
        errors.extend(validate_temperature(temperature))
    return errors


def validate_temperature(points):
    """Check exact signed and nonnegative wire points with equal local totals."""
    errors = []
    expected = {
        "signed": (["1", "0", "1"], None),
        "positive": (["0", "2", "0"], 3),
    }
    if len(points) != len(expected):
        return ["expected exactly two temperature histogram series"]
    seen = set()
    for point in points:
        attributes = point.get("attributes", [])
        room = next((a.get("value", {}).get("stringValue") for a in attributes
                     if a.get("key") == "room"), None)
        if room not in expected or room in seen:
            errors.append(f"unexpected or duplicate temperature room: {room}")
            continue
        seen.add(room)
        buckets, total = expected[room]
        if (point.get("count") != "2" or point.get("bucketCounts") != buckets
                or point.get("explicitBounds") != [-2, 5]):
            errors.append(f"{room}: wrong histogram distribution")
        if total is None and "sum" in point:
            errors.append(f"{room}: sum must be absent after recording a negative sample")
        elif total is not None and point.get("sum") != total:
            errors.append(f"{room}: nonnegative histogram sum was lost")
    return errors


def validate_attribute(attr, where, errors):
    key = attr.get("key")
    if not isinstance(key, str) or not key:
        errors.append(f"{where}: attribute key missing")
        return
    value = attr.get("value")
    if not isinstance(value, dict):
        errors.append(f"{where}: attribute {key} has no value object")
        return
    kinds = [k for k in ("stringValue", "intValue") if k in value]
    if len(kinds) != 1:
        errors.append(f"{where}: attribute {key} has value kinds {kinds}")
        return
    if not isinstance(value[kinds[0]], str):
        errors.append(f"{where}: attribute {key} {kinds[0]} is not a string")


def validate_traces(doc):
    errors = []
    rs = doc.get("resourceSpans")
    if not isinstance(rs, list) or not rs:
        return ["resourceSpans missing"]
    span_count = 0
    child_count = 0
    for r in rs:
        attrs = r.get("resource", {}).get("attributes", [])
        keys = {a.get("key") for a in attrs}
        if "service.name" not in keys:
            errors.append("service.name attribute missing")
        ss = r.get("scopeSpans")
        if not isinstance(ss, list) or not ss:
            errors.append("scopeSpans missing")
            continue
        for scope in ss:
            scope_obj = scope.get("scope", {})
            if scope_obj.get("name") != "shanhai":
                errors.append("scope.name is not shanhai")
            if scope_obj.get("version") != "0.1.0":
                errors.append("scope.version is not 0.1.0")
            spans = scope.get("spans")
            if not isinstance(spans, list) or not spans:
                errors.append("spans missing")
                continue
            for span in spans:
                span_count += 1
                where = f"span {span.get('name')}"
                trace_id = span.get("traceId")
                if not isinstance(trace_id, str) or not HEX32.fullmatch(trace_id):
                    errors.append(f"{where}: traceId is not 32 lowercase hex")
                span_id = span.get("spanId")
                if not isinstance(span_id, str) or not HEX16.fullmatch(span_id):
                    errors.append(f"{where}: spanId is not 16 lowercase hex")
                parent = span.get("parentSpanId")
                if parent is not None:
                    child_count += 1
                    if not isinstance(parent, str) or not HEX16.fullmatch(parent):
                        errors.append(
                            f"{where}: parentSpanId is not 16 lowercase hex"
                        )
                for field in ("startTimeUnixNano", "endTimeUnixNano"):
                    if not isinstance(span.get(field), str):
                        errors.append(f"{where}: {field} is not a string")
                kind = span.get("kind")
                if not isinstance(kind, int) or not 0 <= kind <= 5:
                    errors.append(f"{where}: kind is not a numeric enum")
                status = span.get("status", {})
                code = status.get("code")
                if code not in (0, 2):
                    errors.append(f"{where}: status.code is not 0 or 2")
                for attr in span.get("attributes", []):
                    validate_attribute(attr, where, errors)
    if span_count == 0:
        errors.append("no spans received")
    if child_count == 0:
        errors.append("no child span with parentSpanId received")
    return errors


def describe(name):
    content_type, body = received[name][0]
    print(f"{name}: content-type: {content_type}, {len(body)} bytes")
    return json.loads(body)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reports", action="store_true", help="require Accepted from both report APIs")
    args = parser.parse_args()
    Handler.reports = args.reports
    if args.reports:
        Handler.protocol_version = "HTTP/1.1"
    server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()

    env = dict(
        os.environ,
        SHANHAI_OTLP_REPORTS="1" if args.reports else "0",
        SHANHAI_OTLP_ENDPOINT=f"http://127.0.0.1:{port}/v1/metrics",
        SHANHAI_OTLP_TRACES_ENDPOINT=f"http://127.0.0.1:{port}/v1/traces",
    )
    proc = subprocess.run(
        ["_build/otlp_probe/native/release/build/scripts/otlp_probe/otlp_probe.exe"],
        env=env,
        capture_output=True,
        timeout=30,
    )
    server.shutdown()
    if proc.returncode != 0:
        print(proc.stderr.decode(), file=sys.stderr)
        print("probe failed", file=sys.stderr)
        return 1
    if args.reports and set(proc.stdout.splitlines()) != {
        b"metrics acknowledgment: accepted", b"traces acknowledgment: accepted",
    }:
        print("probe did not report both accepted acknowledgments", file=sys.stderr)
        return 1
    missing = [name for name in ("metrics", "traces") if not received[name]]
    if missing:
        print(f"collector received no {', '.join(missing)}", file=sys.stderr)
        return 1

    failures = []
    if args.reports and any(len(batch) != 1 for batch in received.values()):
        failures.append("expected exactly one POST for each report signal")
    metric_errors = validate_metrics(describe("metrics"), require_temperature=True)
    if metric_errors:
        failures.extend(f"metrics: {e}" for e in metric_errors)
    trace_errors = validate_traces(describe("traces"))
    if trace_errors:
        failures.extend(f"traces: {e}" for e in trace_errors)
    if failures:
        for failure in failures:
            print(f"FAIL: {failure}", file=sys.stderr)
        return 1
    print("otlp metrics payload: ok")
    print("otlp traces payload: ok")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
