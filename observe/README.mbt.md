# shanhai/observe

Metrics and tracing for a Shanhai service.

Import `lztxwd6666/shanhai-web/observe` and `lztxwd6666/shanhai-web/web` in your native app.
Keep the app returned by `with_metrics`: both `wrap` and `try_get` return
a new app. Make a request to an existing route, then fetch `/metrics` to
see the recorded request.

```mbt check
///|
fn with_metrics(app : @web.App, registry : @observe.Registry) -> @web.App {
  app
  .wrap(@observe.metrics(registry))
  .try_get("/metrics", _ => @web.Response::text(registry.render_prometheus()))
}

///|
async test "mount the metrics layer and scrape endpoint together" {
  let registry = @observe.Registry::new()
  let app = with_metrics(
    @web.App::new().try_get("/", _ => @web.Response::text("hello")),
    registry,
  )
  let request = (target : String) => {
    @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
  }
  assert_eq(app.handle(request("/")).inner().status().code, 200)
  let scrape = app.handle(request("/metrics")).inner()
  assert_eq(scrape.status().code, 200)
  assert_true(
    @utf8.decode_lossy(scrape.body().bytes_of()).contains(
      "shanhai_requests_total{method=\"GET\",status=\"2xx\"} 1\n",
    ),
  )
}
```

- OTLP exports counters exactly as `asInt` through the signed 64-bit maximum.
  Larger totals use `asDouble` and may round; the registry and Prometheus text
  still retain the original unsigned value.
- `Registry::inc_with_exemplar(name, trace, labels~)` explicitly links one
  increment to a valid, sampled active trace. Pass the current application
  span context, e.g. `Trace::of_request(req)` inside tracing middleware.
  OTLP exports at most the latest sampled increment per existing counter
  series with its measurement time and trace/span IDs; it never copies
  request baggage or adds a metric label. The exemplar value is the input
  increment (1), not the cumulative total. Plain and unsampled increments
  still update the total without replacing the exemplar. Prometheus text,
  default instrumentation and trace propagation are unchanged. This is a
  last-sample policy, not a reservoir, new series limit, export drain, or
  guarantee the referenced span was accepted by the collector.
- `Registry::observe_with_exemplar(name, value, trace, labels~, bounds~)`
  analogously records an ordinary histogram observation while optionally
  retaining its sampled trace and measurement time. The OTLP exemplar uses
  the exact integer observation, not a bucket boundary, sum, or average.
  It is a single latest sample per existing series, not per bucket;
  Prometheus and histogram snapshots do not expose trace context.
- Counters (`UInt64`), gauges (`Int64`), and latency histograms with verbatim
  labels. Supply escaped label values and use a distinct metric name for each
  type. Customize histogram bounds by passing `bounds=` on first use of each
  name and label set. The registry sorts and deduplicates that array without
  modifying it and keeps the resulting bounds for future observations.
  `latency_buckets` is a copy of the built-in finite bounds, not a global
  configuration setting. Every histogram also has an implicit `+Inf` bucket.
- Prometheus text exposition format 0.0.4, including cumulative `_bucket`,
  `_sum`, and `_count` lines. Buckets reuse an optional trailing label comma
  as the separator before `le`; the registry still stores labels verbatim.
  Each metric family has one `# TYPE` line followed by all of its label sets
  in first-use order. OTLP export decodes quoted
  Prometheus label names and values, including embedded commas and escapes.
  It groups the label sets of each metric family as distinct data points in
  the same metric definition.
  Metrics and traces report the same Shanhai instrumentation scope and
  exporter version, separately from the application's service name.
- The middleware records request counts by bounded method and status class, an
  `shanhai_requests_in_flight` gauge, and a `shanhai_request_duration_ms`
  histogram. The gauge counts running handlers and active producers, not the
  handoff between them. A dropped response head cannot strand a gauge slot.
  HEAD and bodyless replies finish timing at dispatch. A stream that starts
  records one duration from dispatch through completion or cancellation; a
  stream discarded before starting makes no claim about delivery time.

Use `Registry::set` to replace a gauge, or
`Registry::add_gauge(name, delta, labels=...)` to adjust one series and get its
new value. Signed deltas are allowed; an unrecorded series starts at zero.

## Counting responses by registered route

Install `observe.metrics_with_route_counts(registry)` **instead of**
`observe.metrics(registry)` to also expose `shanhai_route_requests_total`.
The counter labels are `route` (the full registered pattern) and `status`
(the status class). For example, two book IDs handled by `/catalog/books/{isbn}`
share a series when their status class is the same. Registrations with the same
pattern share series across methods. Unmatched requests and synthetic responses
without a route registration do not create route series. Existing request
counts, the in-flight gauge and the duration histogram stay unchanged.

The number of route series scales with the number of distinct registered
patterns and observed status classes, not the number of concrete request paths.
If the app registers separate patterns per tenant, those are separate labels.

## Wire-level request outcomes

`request_metrics(registry)` returns a `@web.RequestObserver` for
`server.Config::request_observer`. It records every completed response,
including pre-dispatch early 400/408/413/417/431 responses that never reach a
layer, under distinct wire-level series:
`shanhai_wire_requests_total{method,status,outcome}` and
`shanhai_wire_request_duration_ms`. Labels are bounded: known methods only
(unknown/extension methods collapse to `OTHER`) and status classes. The
dispatch-only `metrics(registry)` layer uses the same bounded method label
in `shanhai_requests_total` and keeps `shanhai_request_duration_ms`.
Registered extension methods previously had their own dispatch labels; they
now share `OTHER`, consistent with wire metrics and OTLP access logs. Standard
method labels and route counts are unchanged. Applications that specifically
need per-extension counts can record explicit custom metrics with controlled
labels. Tracing still records the actual request method. Do not sum the two
built-in counter families, because a dispatched request is observed by both
when both are installed.

## Reading histogram snapshots

Use `Registry::histogram_snapshot(name, labels=...)` to read a recorded
series' normalized finite bounds, per-bucket counts, total and sum together,
or `None` if it was not recorded. The arrays are detached from the registry.
Counts are not cumulative; the final count is for the implicit `+Inf`
bucket. `Registry::histogram` still returns the counts alone.

## Limiting OTLP histogram payloads

`export_metrics` uses `ExporterConfig.max_points` as the maximum number
of finite bounds per histogram series (default 1000). Over the limit,
the exporter sends count and any valid sum without the bucket distribution.
Negative limits are treated as zero, retaining the distribution only for series
with no finite bounds. The size limit does not apply to `encode_otlp`.
Both OTLP paths also omit the distribution if distinct integer bounds round
to the same wire number. An omitted distribution cannot be used to calculate
percentiles.

For a cumulative OTLP histogram, the optional `sum` is sent only while
every recorded sample in that name and label set is nonnegative (including
zero), following the monotonic sum guidance in
[OTLP HistogramDataPoint](https://github.com/open-telemetry/opentelemetry-proto/blob/main/opentelemetry/proto/metrics/v1/metrics.proto).
Once a negative sample is recorded, subsequent exports omit the sum even
if the accumulated total is positive. The count, available bucket
distribution, exemplars, local sum and Prometheus `_sum` are unchanged.
Different label sets retain independent history.

## Reporting metric export acknowledgments

Use `export_metrics_report` to distinguish full acceptance, partial acceptance
(including warnings with zero rejected data points), and an unrecognized
acknowledgment. It reads at most 4096 bytes of acknowledgment
body (plus one byte to detect overflow). A larger HTTP-success body is
`UnrecognizedAcknowledgment`; no second request is sent. The legacy
`export_metrics` still reports HTTP status only.

An empty successful 200 or 204 body is accepted for compatibility. For HTTP 200
JSON, `{}` or a default `partialSuccess` object (zero or omitted count, empty or
omitted message) means accepted. Counts can be decimal strings or plain
nonnegative JSON integers within the signed 64-bit range. Fractional or
exponent notation is not recognized. Unknown top-level fields alongside
a recognized `partialSuccess` object are ignored, but unknown fields inside
that object are not recognized. Other 2xx statuses, unexpected
acknowledgment shapes, and invalid JSON return
`UnrecognizedAcknowledgment`: the collector may already have written data.
Do not retry a partial or unrecognized acknowledgment. To verify accepted
metrics and traces reports against an owned Python collector returning
chunked JSON. The same probe checks that signed and nonnegative histogram
series keep their exact bucket counts while only the nonnegative series
exports a cumulative sum:

```sh
moon build scripts/otlp_probe --target native --release --target-dir _build/otlp_probe --frozen --deny-warn
python3 -B scripts/load/otlp_check.py --reports
```

## Tracing

The `tracing` layer records one server span per request and propagates the W3C
trace context across processes:

```moonbit nocheck
let buffer = SpanBuffer::new()

// Tracing must be **outside the logger**: wrap it first.
// `Trace::of_request` reads only the extensions the tracing layer wrote, so a
// logger wrapped outside tracing sees None instead of a wrong parent span.
let app = app.wrap(tracing(buffer)).wrap(logger_with_trace_context())

// Periodically drain and export the finished spans.
let spans = buffer.drain()
@observe.export_spans(spans, config=@observe.ExporterConfig::new(
  endpoint="http://127.0.0.1:4318/v1/traces",
))
```

- `Trace::parse` / `Trace::to_header` are strict W3C codecs; `Trace::of_request`
  reads `extensions["traceparent"]` only and never falls back to the headers.
- `Span::start` builds root spans (sampled by `sample_ratio`) and child spans
  under a `Trace`. `Span::attribute` is copy-on-write and replaces the
  previous value for an existing key. `Span::finish` clamps a backwards wall
  clock.
- `SpanBuffer` is bounded and drops new spans when full, counting them in
  `dropped()`. Each accepted `push(span)` copies the attribute array, so
  reusing it cannot change a queued span. Use `drain()` to take everything,
  or `drain_batch(max_items)` to take the oldest items up to the limit and
  leave the rest buffered. A nonpositive limit leaves the buffer unchanged.
- `encode_otlp_traces` is a pure OTLP/HTTP JSON encoder; `export_spans` POSTs a
  batch to the complete traces URL (`.../v1/traces`). Its numeric OTLP span
  `flags` field carries the span's own W3C sampled bit (1 or 0); parent
  remoteness is not tracked and is left unknown.

Use `export_spans_report` when you drain a batch and need to know whether
the collector rejected any spans or returned a warning. It reports
`NoSpans` for empty input without contacting a collector. Nonempty input
is sent as supplied, just as with `export_spans`, which retains its
status-only behavior. The acknowledgment rules above also apply here,
with `rejectedSpans` instead of `rejectedDataPoints`. Do not retry a
partial or unrecognized acknowledgment: some spans may already be stored.

The span covers the middleware chain and the handler **after dispatch**. The
server phases before dispatch — head parsing, routing, body reading, and the
400/408/413/417/431 early exits — are **pre-dispatch** and never appear in a
trace. The built-in tracing layer uses the request method as the span
name and the concrete path as `url.path`. When a route was matched, it also
records the registered pattern (including any group prefix) as `http.route`.
Application and group middleware can read that same pattern with
`req.matched_route_pattern()`. No route attribute is added when the pattern
is unavailable.

```mbt check
///|
async test "middleware reads the selected pattern alongside built-in traces" {
  let buffer = @observe.SpanBuffer::new()
  let seen : Array[String?] = []
  let inspect = @web.Layer::new("inspect-pattern", async fn(req, next) {
    seen.push(req.matched_route_pattern())
    next.call(req)
  })
  let app = @web.App::new()
    .try_get("/books/{id}", _ => @web.Response::text("book"))
    .group("/archive", layers=[inspect])
    .try_get("/books/{id}", _ => @web.Response::text("archived book"))
    .done()
    .wrap(@observe.tracing(buffer))
    .wrap(inspect)
  for target in ["/books/7", "/archive/books/7"] {
    let req = @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    assert_eq(app.handle(req).inner().status().code, 200)
    let spans = buffer.drain()
    assert_eq(spans.length(), 1)
    assert_eq(spans[0].name, "GET")
    assert_true(
      spans[0].attributes.any(pair => {
        match pair {
          ("url.path", @observe.AttributeValue::StringValue(path)) =>
            path == target
          _ => false
        }
      }),
    )
  }
  assert_eq(seen, [
    Some("/books/{id}"),
    Some("/archive/books/{id}"),
    Some("/archive/books/{id}"),
  ])
}
```


### Correlating the access log, span and route counter

For a buffered HTTP response, install tracing before the trace-aware JSON
log layer, then install route metrics on the same app:

```moonbit nocheck
///|
let app = app
  .wrap(@observe.tracing(buffer))
  .wrap(
    @mw.logger_with_trace_context(config=@mw.LoggerConfig::default().json()),
  )
  .wrap(@observe.metrics_with_route_counts(registry))
```

Use `trace_id` and `span_id` from the JSON access log to correlate with the
server span. The incoming parent span ID is not the server's span ID.
Route metrics use the registered pattern and status class; they deliberately
do not carry request-specific trace IDs.

[The catalog interop example](../server/observe_interop/main.mbt) makes one
actual HTTP/1.1 request with a synthetic sampled parent context, drains the
completed server span, and exports spans and metrics to a separate local
OTLP/HTTP JSON receiver. Run from this checkout with Python 3:

```sh
moon build server/observe_interop --target native --frozen --deny-warn
python3 -B scripts/load/observe_request_check.py _build/native/debug/build/server/observe_interop/observe_interop.exe
```

The receiver verifies the exact child IDs in the log and exported trace, the
registered route and concrete path, status 200, and the exported route counter
of one. Both exports require accepted acknowledgments. The fixture uses
disposable loopback listeners; it does not claim OTLP log transport, a real
collector deployment, or streaming-completion timing.


## Export bounded OTLP access logs

Create an `AccessLogBuffer` with `AccessLogBuffer::new()` (256 records by
default, hard cap 2048), then install `access_logs(buffer)` with `App::wrap`.
If also using `tracing(spans)`, wrap it first (outside the access log layer)
to attach the actual local server span ID, never the incoming parent ID.
`AccessLogBuffer::dropped()` counts new records discarded on a full buffer.
The `AccessLogExportOutcome` reports no records, accepted, partial success, or
an acknowledgment whose acceptance is unknown.

Each record describes a completed dispatch, not a completed wire response.
Only registered patterns at most 256 string units long are recorded. Records
have a fixed body and include the pattern, bounded method, status, timestamp,
and dispatch duration, plus local trace/span IDs when available. They do not
include a concrete path, query, body, request headers, or error detail.

Call `export_access_logs(buffer, config=...)` outside the request with an
`ExporterConfig` pointing to the full `/v1/logs` endpoint. It drains at most
`max_points` in queue order, posts OTLP/HTTP JSON once, and never retries or
requeues that batch. The exchange has a five-second deadline and a 4096-byte
acknowledgment cap; warning text is not surfaced. It does not install
background delivery or change existing metrics/trace exporters.

```sh
moon build examples/otlp_access_logs --target native --frozen --deny-warn
python3 -B examples/otlp_access_logs/check.py _build/native/debug/build/examples/otlp_access_logs/otlp_access_logs.exe
```

The owned Python loopback collector correlates a sampled HTTP GET with its
OTLP log, trace and metric exemplars. A separate unsampled GET keeps a local
span ID and flags zero in the log and propagates `-00` on its downstream
child context; metrics still record observations without exemplars and the
collector receives no trace request. The same example's
`--extension-method` mode verifies a registered WebDAV PROPFIND routed over
local HTTP/1.1: exactly one dispatch and wire counter share the same bounded
method label as the OTLP access log, while the correlated trace retains the
actual method. This does not establish general collector conformance.
