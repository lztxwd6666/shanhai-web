# Bounded OTLP access logs

Each run of this native example issues one local HTTP GET and captures the registered route's
dispatch record, and exports the log, server span, two counters and two render-duration histograms to an independent
loopback collector. One counter explicitly exemplifies its increment with
the current server span. The linked histogram samples a measured render
duration; an ordinary counter and companion histogram have no exemplars.

The report route fetches its reply from a fixed loopback peer using the
ordinary Shanhai Client. The application starts a client span under the
inbound server span and sends only that child context in the outgoing
`traceparent`. The independent peer sees the exact child ID, and the
collector verifies both exported span IDs and their parent relationship.
The log and metric exemplars still link to the server span. This is an
explicit instrumentation recipe, not automatic outbound propagation,
baggage forwarding, or a third-party tracing SDK.

From the repository root:

```sh
moon build examples/otlp_access_logs --target native --frozen --deny-warn
python3 -B examples/otlp_access_logs/check.py _build/native/debug/build/examples/otlp_access_logs/otlp_access_logs.exe
```

The checker uses separate sampled and unsampled runs with fresh buffers. In
the sampled run it verifies the exact log attribute allowlist, resource and scope,
matching trace and span IDs across all three signals, the sampled bit on both
exported spans and the log, the metric sample and
timestamp, and all three successful collector acknowledgments. The unsampled run uses
the same report route and instrument calls. Its access log retains the trace ID
and a local server span ID with flags zero, and the downstream child
`traceparent` ends in `-00`. Both counters and histograms still record one
measurement each, but emit no exemplar. No trace batch is posted.
The log contains the registered pattern rather than the concrete path. It
does not contain request bodies, headers, or response data. This is a local
interop fixture, not a general collector or deployment configuration.

### Verify bounded method correlation

Use the same native build and independent Python collector with:

```sh
python3 -B examples/otlp_access_logs/check.py \
  _build/native/debug/build/examples/otlp_access_logs/otlp_access_logs.exe --extension-method
```

This mode sends one registered WebDAV PROPFIND request over local HTTP/1.1.
It installs dispatch route counts and the wire request observer together.
Both exported request counters contain exactly one successful event with
`method=OTHER`, agreeing with the OTLP access log. The route counter still
uses the registered pattern, and the correlated server span retains
`PROPFIND` as its name and actual method attribute. This is label parity
evidence, not a load test. The normal GET sampled/unsampled checks above
remain separate.

See [the access log API](../../observe/README.mbt.md#export-bounded-otlp-access-logs)
for buffer limits, explicit draining, and acknowledgment semantics.

## Verify explicit trace context over direct HTTPS

With Node.js and OpenSSL available, run the independent HTTP/2-only peer
using the same native example build:

```sh
python3 -B examples/otlp_access_logs/check_https.py \
  _build/native/debug/build/examples/otlp_access_logs/otlp_access_logs.exe
```

The application sends the canonical child `traceparent` explicitly with
`Client::send`, verifies the temporary CA and original `localhost` name,
and follows one same-origin redirect. The independent peer confirms HTTP/2
and the exact same child header at both routes, and the Python OTLP
collector matches that child to the exported trace, server access log,
and server-linked metric exemplars. The recipe does not forward baggage
or tracestate, and does not add propagation to arbitrary outgoing requests.
