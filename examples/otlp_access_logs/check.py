"""Verify sampled and unsampled report telemetry at an independent collector."""
import http.server
import json
from pathlib import Path
import re
import subprocess
import sys
import threading


def collect(binary, *, sampled, https_wire=None, extension=False):
    signals = {}
    downstream = []

    class Collector(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            assert self.path == "/report-source"
            downstream.append(self.headers.get_all("traceparent", []))
            self.send_response(200)
            self.send_header("Content-Length", "12")
            self.end_headers()
            self.wfile.write(b"report ready")

        def do_POST(self):
            assert self.path in ("/v1/logs", "/v1/traces", "/v1/metrics") and self.path not in signals
            assert self.headers["Content-Type"] == "application/json"
            length = int(self.headers["Content-Length"])
            assert 0 < length < (8192 if extension else 4096)
            signals[self.path] = json.loads(self.rfile.read(length))
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"{}")

        def log_message(self, *_args):
            pass

    with http.server.HTTPServer(("127.0.0.1", 0), Collector) as collector:
        worker = threading.Thread(target=collector.serve_forever)
        worker.start()
        try:
            extra = ["--propfind"] if extension else ([] if sampled else ["--unsampled"])
            subprocess.run([binary, str(collector.server_port), *extra], check=True, timeout=12)
        finally:
            collector.shutdown()
            worker.join(2)

    if https_wire is not None:
        assert downstream == [], downstream
        wire = json.loads(https_wire.read_text())
        assert wire["alpn"] == "h2"
        assert wire["paths"] == ["/report-source", "/report-receipt"]
        assert len(wire["headers"]) == 2 and wire["headers"][0] == wire["headers"][1]
        downstream = [wire["headers"][0]]

    return signals, downstream


def check_common(signals, *, sampled, extension=False):
    expected_signals = {"/v1/logs", "/v1/metrics"}
    if sampled:
        expected_signals.add("/v1/traces")
    assert set(signals) == expected_signals
    resources, = signals["/v1/logs"]["resourceLogs"]
    scope, = resources["scopeLogs"]
    log, = scope["logRecords"]
    assert set(log) == {"timeUnixNano", "body", "attributes", "traceId", "spanId", "flags"}
    assert log["body"] == {"stringValue": "HTTP request dispatched"}
    assert int(log["timeUnixNano"]) > 0 and log["flags"] == int(sampled)
    assert re.fullmatch("[0-9a-f]{32}", log["traceId"])
    assert re.fullmatch("[0-9a-f]{16}", log["spanId"])
    assert log["traceId"] == "0123456789abcdef0123456789abcdef"
    assert log["spanId"] not in ("0000000000000000", "0123456789abcdef")
    attrs = {entry["key"]: entry["value"] for entry in log["attributes"]}
    assert len(log["attributes"]) == 4
    assert int(attrs.pop("shanhai.dispatch.duration_ms")["intValue"]) >= 0
    assert attrs == {"http.route": {"stringValue": "/report/{id}"},
                     "http.request.method": {"stringValue": "OTHER" if extension else "GET"},
                     "http.response.status_code": {"intValue": "200"}}
    metrics_resource, = signals["/v1/metrics"]["resourceMetrics"]
    metrics_scope, = metrics_resource["scopeMetrics"]
    assert metrics_resource["resource"] == resources["resource"]
    assert metrics_scope["scope"] == scope["scope"]
    sums = [m for m in metrics_scope["metrics"] if "sum" in m]
    assert all(len(m["sum"]["dataPoints"]) == 1 for m in sums)
    points = {m["name"]: m["sum"]["dataPoints"][0] for m in sums}
    counters = {"reports_received_total", "reports_ready_total"}
    if extension:
        counters |= {"shanhai_requests_total", "shanhai_route_requests_total", "shanhai_wire_requests_total"}
    assert set(points) == counters
    if extension:
        check_extension_counters(points, attrs["http.request.method"]["stringValue"])
    assert points["reports_received_total"]["asInt"] == "1"
    assert "exemplars" not in points["reports_received_total"]
    ready = points["reports_ready_total"]
    assert ready["asInt"] == "1"
    histograms = {m["name"]: m["histogram"]["dataPoints"][0]
                  for m in metrics_scope["metrics"] if "histogram" in m}
    ordinary, linked = (histograms[name] for name in ("report_render_ms", "report_render_sampled_ms"))
    assert ordinary["count"] == linked["count"] == "1"
    assert ordinary["sum"] == linked["sum"] >= 0
    assert ordinary["bucketCounts"] == linked["bucketCounts"]
    assert "exemplars" not in ordinary
    return resources, scope, log, ready, ordinary, linked


def check_extension_counters(points, method):
    expected = {
        "shanhai_requests_total": {"method": method, "status": "2xx"},
        "shanhai_route_requests_total": {"route": "/report/{id}", "status": "2xx"},
        "shanhai_wire_requests_total": {"method": method, "status": "2xx", "outcome": "completed"},
    }
    for name, labels in expected.items():
        point = points[name]
        assert point["asInt"] == "1", (name, point)
        assert {a["key"]: a["value"]["stringValue"] for a in point["attributes"]} == labels, (name, point)


def check_sampled(signals, downstream, *, extension=False):
    resources, scope, log, ready, ordinary, linked = check_common(signals, sampled=True, extension=extension)
    trace_resource, = signals["/v1/traces"]["resourceSpans"]
    span_scope, = trace_resource["scopeSpans"]
    by_kind = {span["kind"]: span for span in span_scope["spans"]}
    assert len(span_scope["spans"]) == 2
    assert set(by_kind) == {2, 3}
    span, child = by_kind[2], by_kind[3]
    for exported in (span, child):
        assert type(exported.get("flags")) is int and exported["flags"] == log["flags"] == 1, exported
    assert span["name"] == ("PROPFIND" if extension else "GET")
    attributes = {entry["key"]: entry["value"] for entry in span["attributes"]}
    assert attributes["http.request.method"] == {"stringValue": span["name"]}
    assert child["name"] == "report.origin"
    assert child["traceId"] == span["traceId"] and child["parentSpanId"] == span["spanId"]
    assert child["spanId"] != span["spanId"]
    assert downstream == [[f'00-{span["traceId"]}-{child["spanId"]}-01']]
    assert scope["scope"] == span_scope["scope"]
    assert resources["resource"] == trace_resource["resource"]
    assert (log["traceId"], log["spanId"]) == (span["traceId"], span["spanId"])
    assert span["parentSpanId"] == "0123456789abcdef"
    sample, = ready["exemplars"]
    assert set(sample) == {"asInt", "timeUnixNano", "traceId", "spanId"}
    assert sample["asInt"] == "1"
    assert int(ready["startTimeUnixNano"]) <= int(sample["timeUnixNano"]) <= int(ready["timeUnixNano"])
    assert (sample["traceId"], sample["spanId"]) == (span["traceId"], span["spanId"])
    latency, = linked["exemplars"]
    assert set(latency) == {"asInt", "timeUnixNano", "traceId", "spanId"}
    assert int(latency["asInt"]) == ordinary["sum"]
    assert int(linked["startTimeUnixNano"]) <= int(latency["timeUnixNano"]) <= int(linked["timeUnixNano"])
    assert (latency["traceId"], latency["spanId"]) == (span["traceId"], span["spanId"])
    print("collector acknowledged sampled flags on child and server spans, matching the access log and downstream context")


def check_unsampled(signals, downstream):
    _, _, log, ready, _, linked = check_common(signals, sampled=False)
    assert "exemplars" not in ready and "exemplars" not in linked
    [headers] = downstream
    [value] = headers
    match = re.fullmatch(r"00-([0-9a-f]{32})-([0-9a-f]{16})-00", value)
    assert match is not None, value
    trace, child = match.groups()
    assert trace == log["traceId"]
    assert child not in ("0000000000000000", "0123456789abcdef", log["spanId"])
    print("collector received unsampled access log and metric totals, but no trace request or exemplar")


def main():
    if len(sys.argv) == 3 and sys.argv[2] == "--extension-method":
        check_sampled(*collect(sys.argv[1], sampled=True, extension=True), extension=True)
        print("registered PROPFIND: dispatch/wire metric labels and OTLP log agree on OTHER; trace retains actual method")
        return
    if len(sys.argv) == 3:
        check_sampled(*collect(sys.argv[1], sampled=True, https_wire=Path(sys.argv[2])))
        return
    check_sampled(*collect(sys.argv[1], sampled=True))
    check_unsampled(*collect(sys.argv[1], sampled=False))


if __name__ == "__main__":
    main()
