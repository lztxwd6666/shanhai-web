# Bounded OTLP access logs

This native example issues one local HTTP GET, captures the registered route's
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

The checker verifies the exact log attribute allowlist, resource and scope,
matching trace and span IDs across all three signals, the metric sample and
timestamp, and all three successful collector acknowledgments.
The log contains the registered pattern rather than the concrete path. It
does not contain request bodies, headers, or response data. This is a local
interop fixture, not a general collector or deployment configuration.

See [the access log API](../../observe/README.mbt.md#export-bounded-otlp-access-logs)
for buffer limits, explicit draining, and acknowledgment semantics.
