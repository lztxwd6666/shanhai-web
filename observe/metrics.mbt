///|
/// A minimal, allocation-light metrics registry.
///
/// Counters and gauges only: histograms need coordination with a backend's
/// bucketing scheme, which belongs in an exporter, not the framework. The
/// registry is plain data so it can be rendered as Prometheus text, JSON, or
/// read directly by tests.
pub struct Registry {
  counters : Array[Counter]
  gauges : Array[Gauge]
}

///|
pub struct Counter {
  name : String
  labels : String
  mut value : UInt64
}

///|
pub struct Gauge {
  name : String
  labels : String
  mut value : Int64
}

///|
pub fn Registry::new() -> Registry {
  { counters: [], gauges: [], }
}

///|
/// Increment a counter by one, creating it on first use.
pub fn Registry::inc(
  self : Registry,
  name : String,
  labels~ : String = "",
) -> Unit {
  for c in self.counters {
    if c.name == name && c.labels == labels {
      c.value = c.value + 1UL
      return
    }
  }
  self.counters.push({ name, labels, value: 1UL, })
}

///|
pub fn Registry::add(
  self : Registry,
  name : String,
  delta : UInt64,
  labels~ : String = "",
) -> Unit {
  for c in self.counters {
    if c.name == name && c.labels == labels {
      c.value = c.value + delta
      return
    }
  }
  self.counters.push({ name, labels, value: delta, })
}

///|
/// Set a gauge.
pub fn Registry::set(
  self : Registry,
  name : String,
  value : Int64,
  labels~ : String = "",
) -> Unit {
  for g in self.gauges {
    if g.name == name && g.labels == labels {
      g.value = value
      return
    }
  }
  self.gauges.push({ name, labels, value, })
}

///|
pub fn Registry::counter_value(
  self : Registry,
  name : String,
  labels~ : String = "",
) -> UInt64 {
  for c in self.counters {
    if c.name == name && c.labels == labels {
      return c.value
    }
  }
  0UL
}

///|
/// Render the registry in Prometheus text exposition format 0.0.4.
pub fn Registry::render_prometheus(self : Registry) -> String {
  let out = @buffer.Buffer()
  for c in self.counters {
    out.write_string_utf8("# TYPE ")
    out.write_string_utf8(c.name)
    out.write_string_utf8(" counter\n")
    out.write_string_utf8(c.name)
    out.write_string_utf8(with_labels(c.labels))
    out.write_string_utf8(" ")
    out.write_string_utf8(c.value.to_string())
    out.write_string_utf8("\n")
  }
  for g in self.gauges {
    out.write_string_utf8("# TYPE ")
    out.write_string_utf8(g.name)
    out.write_string_utf8(" gauge\n")
    out.write_string_utf8(g.name)
    out.write_string_utf8(with_labels(g.labels))
    out.write_string_utf8(" ")
    out.write_string_utf8(g.value.to_string())
    out.write_string_utf8("\n")
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn with_labels(labels : String) -> String {
  if labels.length() == 0 {
    "".to_string()
  } else {
    "{" + labels + "}"
  }
}

///|
/// The metrics middleware: counts requests by method and status class, and
/// tracks in-flight requests.
pub fn metrics(registry : Registry) -> @web.Layer {
  @web.Layer::new("metrics", (req, next) => {
    registry.inc("shanhai_requests_in_flight")
    let response = next.call_or_error(req)
    registry.add("shanhai_requests_in_flight", 0UL)
    let status = response.inner().status().code
    let class = (status / 100).to_string() + "xx"
    registry.inc(
      "shanhai_requests_total",
      labels="method=\"\{req.verb().text()}\",status=\"\{class}\"",
    )
    response
  })
}

///|
test "counter and gauge" {
  let r = Registry::new()
  r.inc("hits")
  r.inc("hits")
  r.add("hits", 3UL)
  assert_eq(r.counter_value("hits"), 5UL)
  r.set("queue_depth", 42L)
  let text = r.render_prometheus()
  assert_true(text.contains("# TYPE hits counter"))
  assert_true(text.contains("hits 5"))
  assert_true(text.contains("queue_depth 42"))
}

///|
test "label rendering" {
  let r = Registry::new()
  r.inc("reqs", labels="method=\"GET\"")
  let text = r.render_prometheus()
  assert_true(text.contains("reqs{method=\"GET\"} 1"))
}
