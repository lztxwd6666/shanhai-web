"""Correlate an owned HTTP request's JSON access log, OTLP span and metrics."""

import http.server
import json
import os
from pathlib import Path
import subprocess
import sys
import threading

from otlp_check import validate_metrics, validate_traces

TRACE = "4bf92f3577b34da6a3ce929d0e0e4736"
PARENT = "00f067aa0ba902b7"
ROUTE = "/catalog/books/{isbn}"
PATH = "/catalog/books/9780141182803"
SERVICE = "catalog-interop"


class Collector(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers["Content-Length"])
        assert 0 < length <= 65536
        assert self.headers["Content-Type"] == "application/json"
        assert self.path in ("/v1/traces", "/v1/metrics")
        assert self.path not in self.server.received
        self.server.received[self.path] = json.loads(self.rfile.read(length))
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

    def log_message(self, *_):
        pass


def attrs(items):
    return {item["key"]: item["value"] for item in items}


def correlate(lines, received):
    assert len(lines) == 1, "exactly one request log expected"
    log = json.loads(lines[0])
    traces = received["/v1/traces"]
    metrics = received["/v1/metrics"]
    assert not validate_traces(traces)
    assert not validate_metrics(metrics)
    trace_resource, = traces["resourceSpans"]
    metric_resource, = metrics["resourceMetrics"]
    for resource in (trace_resource, metric_resource):
        assert attrs(resource["resource"]["attributes"])["service.name"] == {"stringValue": SERVICE}
    trace_scope, = trace_resource["scopeSpans"]
    span, = trace_scope["spans"]
    assert span["traceId"] == TRACE and span["parentSpanId"] == PARENT
    assert span["spanId"] != PARENT
    assert (log["trace_id"], log["span_id"]) == (TRACE, span["spanId"])
    assert (log["method"], log["path"], log["status"]) == ("GET", PATH, 200)
    attributes = attrs(span["attributes"])
    assert attributes["http.route"] == {"stringValue": ROUTE}
    assert attributes["url.path"] == {"stringValue": PATH}
    assert attributes["http.response.status_code"] == {"intValue": "200"}
    scope, = metric_resource["scopeMetrics"]
    route, = [metric for metric in scope["metrics"] if metric["name"] == "shanhai_route_requests_total"]
    point, = route["sum"]["dataPoints"]
    assert point["asInt"] == "1"
    assert attrs(point["attributes"]) == {
        "route": {"stringValue": ROUTE}, "status": {"stringValue": "2xx"},
    }


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: observe_request_check.py <observe_interop executable>")
    binary = Path(sys.argv[1]).resolve(strict=True)
    with http.server.HTTPServer(("127.0.0.1", 0), Collector) as collector:
        collector.received = {}
        worker = threading.Thread(target=collector.serve_forever, daemon=True)
        worker.start()
        try:
            proc = subprocess.run(
                [str(binary)], env=dict(os.environ, SHANHAI_OBSERVE_FIXTURE_PORT=str(collector.server_port)),
                capture_output=True, text=True, timeout=20, check=True,
            )
            correlate(proc.stdout.splitlines(), collector.received)
        finally:
            collector.shutdown()
            worker.join(timeout=2)
    print("verified one catalog request: JSON log and exported span IDs match; OTLP route count is one")


if __name__ == "__main__":
    main()
