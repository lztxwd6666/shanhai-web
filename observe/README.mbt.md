# shanhai/observe

Metrics for a Shanhai service.

```moonbit nocheck
let registry = Registry::new()
app.wrap(metrics(registry))

// expose them
app.get("/metrics", _ => Response::text(registry.render_prometheus()))
```

- Counters (`UInt64`) and gauges (`Int64`) with verbatim labels.
- Prometheus text exposition format 0.0.4.
- The middleware records request counts by method and status class plus an
  in-flight gauge.
