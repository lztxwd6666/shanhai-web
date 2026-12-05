# shanhai/observe

Metrics for a Shanhai service.

```moonbit nocheck
let registry = Registry::new()
app.wrap(metrics(registry))

// expose them
app.get("/metrics", _ => Response::text(registry.render_prometheus()))
```

- Counters (`UInt64`), gauges (`Int64`), and latency histograms with verbatim
  labels.
- Prometheus text exposition format 0.0.4, including cumulative `_bucket`,
  `_sum`, and `_count` lines.
- The middleware records request counts by method and status class, an
  in-flight gauge, and a `shanhai_request_duration_ms` histogram.
