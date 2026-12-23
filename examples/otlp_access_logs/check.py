"""Verify one allowed OTLP access record against an independently received span."""
import http.server
import json
import re
import subprocess
import sys
import threading


def main():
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
            assert 0 < length < 4096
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
            subprocess.run([sys.argv[1], str(collector.server_port)], check=True, timeout=12)
        finally:
            collector.shutdown()
            worker.join(2)

    resources, = signals["/v1/logs"]["resourceLogs"]
    scope, = resources["scopeLogs"]
    log, = scope["logRecords"]
    trace_resource, = signals["/v1/traces"]["resourceSpans"]
    span_scope, = trace_resource["scopeSpans"]
    by_kind = {span["kind"]: span for span in span_scope["spans"]}
    assert len(span_scope["spans"]) == 2
    assert set(by_kind) == {2, 3}
    span, child = by_kind[2], by_kind[3]
    assert child["name"] == "report.origin"
    assert child["traceId"] == span["traceId"] and child["parentSpanId"] == span["spanId"]
    assert child["spanId"] != span["spanId"]
    assert downstream == [[f'00-{span["traceId"]}-{child["spanId"]}-01']]
    assert scope["scope"] == span_scope["scope"]
    assert resources["resource"] == trace_resource["resource"]
    assert set(log) == {"timeUnixNano", "body", "attributes", "traceId", "spanId", "flags"}
    assert log["body"] == {"stringValue": "HTTP request dispatched"}
    assert int(log["timeUnixNano"]) > 0 and log["flags"] == 1
    assert re.fullmatch("[0-9a-f]{32}", log["traceId"])
    assert re.fullmatch("[0-9a-f]{16}", log["spanId"])
    assert (log["traceId"], log["spanId"]) == (span["traceId"], span["spanId"])
    assert log["traceId"] == "0123456789abcdef0123456789abcdef"
    assert span["parentSpanId"] == "0123456789abcdef"
    assert log["spanId"] != span["parentSpanId"]
    attrs = {entry["key"]: entry["value"] for entry in log["attributes"]}
    assert len(log["attributes"]) == 4
    assert int(attrs.pop("shanhai.dispatch.duration_ms")["intValue"]) >= 0
    assert attrs == {"http.route": {"stringValue": "/report/{id}"},
                     "http.request.method": {"stringValue": "GET"},
                     "http.response.status_code": {"intValue": "200"}}
    metrics_resource, = signals["/v1/metrics"]["resourceMetrics"]
    metrics_scope, = metrics_resource["scopeMetrics"]
    assert metrics_resource["resource"] == resources["resource"]
    assert metrics_scope["scope"] == scope["scope"]
    points = {m["name"]: m["sum"]["dataPoints"][0] for m in metrics_scope["metrics"] if "sum" in m}
    assert set(points) == {"reports_received_total", "reports_ready_total"}
    assert points["reports_received_total"]["asInt"] == "1"
    assert "exemplars" not in points["reports_received_total"]
    ready = points["reports_ready_total"]
    assert ready["asInt"] == "1"
    sample, = ready["exemplars"]
    assert set(sample) == {"asInt", "timeUnixNano", "traceId", "spanId"}
    assert sample["asInt"] == "1"
    assert int(ready["startTimeUnixNano"]) <= int(sample["timeUnixNano"]) <= int(ready["timeUnixNano"])
    assert (sample["traceId"], sample["spanId"]) == (span["traceId"], span["spanId"])
    histograms = {m["name"]: m["histogram"]["dataPoints"][0]
                  for m in metrics_scope["metrics"] if "histogram" in m}
    ordinary, linked = (histograms[name] for name in ("report_render_ms", "report_render_sampled_ms"))
    assert ordinary["count"] == linked["count"] == "1"
    assert ordinary["sum"] == linked["sum"] >= 0
    assert ordinary["bucketCounts"] == linked["bucketCounts"]
    assert "exemplars" not in ordinary
    latency, = linked["exemplars"]
    assert set(latency) == {"asInt", "timeUnixNano", "traceId", "spanId"}
    assert int(latency["asInt"]) == ordinary["sum"]
    assert int(linked["startTimeUnixNano"]) <= int(latency["timeUnixNano"]) <= int(linked["timeUnixNano"])
    assert (latency["traceId"], latency["spanId"]) == (span["traceId"], span["spanId"])
    print("collector acknowledged the outbound child span, server span, and matching access log and metric exemplars")


if __name__ == "__main__":
    main()
