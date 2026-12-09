///|
/// A minimal, allocation-light metrics registry.
///
/// Counters, gauges, and latency histograms, all rendered as Prometheus text.
/// The histogram buckets are the ones a request-serving system almost always
/// wants (1 ms to 5 s), and a name/label pair maps to one bucket set.
///
/// The registry is plain data so it can be rendered by an exporter, read
/// directly by tests, or served from a handler.
pub struct Registry {
  counters : Array[Counter]
  gauges : Array[Gauge]
  histograms : Array[Histogram]
  /// When this registry started, in Unix nanoseconds.
  ///
  /// OTLP a cumulative series must name the moment its accumulation began.
  /// Every point carried `startTimeUnixNano: "0"` before, which told a
  /// collector the series had been accumulating since 1970 — some backends
  /// treat that as a corrupt or absurd value. This is that moment.
  created_unix_nano : Int64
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
/// A latency histogram with fixed bucket bounds, in milliseconds.
pub struct Histogram {
  name : String
  labels : String
  /// Upper bounds, ascending; the last bucket is +Inf.
  bounds : Array[Int64]
  /// Count per bucket, including the +Inf bucket at the end.
  counts : Array[UInt64]
  mut total : UInt64
  mut sum : Int64
}

///|
/// The default latency buckets: 1, 5, 10, 25, 50, 100, 250, 500, 1000, 2500,
/// 5000 ms, then +Inf.
pub let latency_buckets : Array[Int64] = [
  1L, 5L, 10L, 25L, 50L, 100L, 250L, 500L, 1000L, 2500L, 5000L,
]

///|
pub fn Registry::new() -> Registry {
  {
    counters: [],
    gauges: [],
    histograms: [],
    created_unix_nano: @util.now_millis() * 1_000_000L,
  }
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
pub fn Registry::gauge_value(
  self : Registry,
  name : String,
  labels~ : String = "",
) -> Int64 {
  for g in self.gauges {
    if g.name == name && g.labels == labels {
      return g.value
    }
  }
  0L
}

///|
/// Record one observation in a histogram, creating it on first use.
pub fn Registry::observe(
  self : Registry,
  name : String,
  value : Int64,
  labels~ : String = "",
  bounds~ : Array[Int64] = latency_buckets,
) -> Unit {
  for h in self.histograms {
    if h.name == name && h.labels == labels {
      h.record(value)
      return
    }
  }
  let counts = []
  for _ in bounds {
    counts.push(0UL)
  }
  // One extra bucket for +Inf.
  counts.push(0UL)
  let h : Histogram = {
    name,
    labels,
    bounds: bounds.copy(),
    counts,
    total: 0UL,
    sum: 0L,
  }
  h.record(value)
  self.histograms.push(h)
}

///|
fn Histogram::record(self : Histogram, value : Int64) -> Unit {
  self.total = self.total + 1UL
  self.sum = self.sum + value
  let mut placed = false
  for i in 0..<self.bounds.length() {
    if !placed && value <= self.bounds[i] {
      self.counts[i] = self.counts[i] + 1UL
      placed = true
    }
  }
  if !placed {
    let last = self.counts.length() - 1
    self.counts[last] = self.counts[last] + 1UL
  }
}

///|
/// The bucket counts of a histogram, or empty when it has not been recorded.
pub fn Registry::histogram(
  self : Registry,
  name : String,
  labels~ : String = "",
) -> Array[UInt64]? {
  for h in self.histograms {
    if h.name == name && h.labels == labels {
      return Some(h.counts.copy())
    }
  }
  None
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
  for h in self.histograms {
    render_histogram(out, h)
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
    // In-flight is a gauge that rises and falls; recording it as a counter made
    // it climb forever. The increment and the deferred decrement are
    // synchronous, so an interleaved request cannot lose an update.
    let in_flight = "shanhai_requests_in_flight"
    let started = @util.now_millis()
    registry.set(in_flight, registry.gauge_value(in_flight) + 1L)
    let response = next.call_or_error(req)
    let status = response.inner().status().code
    let class = (status / 100).to_string() + "xx"
    registry.inc(
      "shanhai_requests_total",
      labels="method=\"\{req.verb().text()}\",status=\"\{class}\"",
    )
    // A streaming body runs after this layer returns: the producer is pumped by
    // the driver once the head is written. Both the duration and the in-flight
    // gauge must follow the body, not the head. Recording them here would make
    // a ten-minute SSE stream look instantaneous and would drop in-flight to
    // zero the moment the stream started.
    match response.take_stream() {
      None => {
        registry.set(in_flight, registry.gauge_value(in_flight) - 1L)
        record_duration(registry, started)
        response
      }
      Some(produce) =>
        response.with_stream(async fn(sink) {
          // Decrement and record on both the normal and the raised path: defer
          // runs as the producer unwinds, and nothing here changes the error's
          // type.
          defer {
            registry.set(in_flight, registry.gauge_value(in_flight) - 1L)
            record_duration(registry, started)
          }
          produce(sink)
        })
    }
  })
}

///|
/// Record the wall-clock time since `started`, clamped at zero.
///
/// There is no monotonic clock in the runtime, so a backward clock step could
/// make this negative; clamp it rather than record a bogus bucket.
fn record_duration(registry : Registry, started : Int64) -> Unit {
  let raw = @util.now_millis() - started
  let elapsed = if raw < 0L { 0L } else { raw }
  // Latency is recorded without a method label on purpose: the bucket count
  // multiplies by label cardinality, and a per-method SLO is rare.
  registry.observe("shanhai_request_duration_ms", elapsed)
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

///|
/// Prometheus histogram text: cumulative `_bucket` lines, then `_sum`/`_count`.
fn render_histogram(out : @buffer.Buffer, h : Histogram) -> Unit {
  out.write_string_utf8("# TYPE ")
  out.write_string_utf8(h.name)
  out.write_string_utf8(" histogram\n")
  let mut cumulative = 0UL
  for i in 0..<h.bounds.length() {
    cumulative = cumulative + h.counts[i]
    out.write_string_utf8(h.name)
    out.write_string_utf8("_bucket")
    out.write_string_utf8(bucket_labels(h.labels, h.bounds[i].to_string()))
    out.write_string_utf8(" ")
    out.write_string_utf8(cumulative.to_string())
    out.write_string_utf8("\n")
  }
  // The +Inf bucket equals the total count.
  out.write_string_utf8(h.name)
  out.write_string_utf8("_bucket")
  out.write_string_utf8(bucket_labels(h.labels, "+Inf"))
  out.write_string_utf8(" ")
  out.write_string_utf8(h.total.to_string())
  out.write_string_utf8("\n")
  out.write_string_utf8(h.name)
  out.write_string_utf8("_sum")
  out.write_string_utf8(with_labels(h.labels))
  out.write_string_utf8(" ")
  out.write_string_utf8(h.sum.to_string())
  out.write_string_utf8("\n")
  out.write_string_utf8(h.name)
  out.write_string_utf8("_count")
  out.write_string_utf8(with_labels(h.labels))
  out.write_string_utf8(" ")
  out.write_string_utf8(h.total.to_string())
  out.write_string_utf8("\n")
}

///|
fn bucket_labels(labels : String, bound : String) -> String {
  if labels.length() == 0 {
    "{le=\"" + bound + "\"}"
  } else {
    "{" + labels + ",le=\"" + bound + "\"}"
  }
}

///|
test "histogram buckets are cumulative and summed" {
  let r = Registry::new()
  r.observe("lat", 3L)
  r.observe("lat", 30L)
  r.observe("lat", 9000L)
  let counts = match r.histogram("lat") {
    Some(c) => c
    None => fail("no histogram")
  }
  // 3 <= 5, 30 <= 50, 9000 is only in +Inf.
  assert_eq(counts.length(), latency_buckets.length() + 1)
  assert_eq(counts[1], 1UL)
  assert_eq(counts[4], 1UL)
  assert_eq(counts[counts.length() - 1], 1UL)
  let text = r.render_prometheus()
  assert_true(text.contains("# TYPE lat histogram"))
  assert_true(text.contains("lat_bucket{le=\"5\"} 1"))
  assert_true(text.contains("lat_bucket{le=\"+Inf\"} 3"))
  assert_true(text.contains("lat_sum 9033"))
  assert_true(text.contains("lat_count 3"))
}

///|
test "histogram with labels renders both" {
  let r = Registry::new()
  r.observe("lat", 10L, labels="route=\"/a\"")
  let text = r.render_prometheus()
  assert_true(text.contains("lat_bucket{route=\"/a\",le=\"10\"} 1"))
}

///|
test "a gauge can rise and fall" {
  let r = Registry::new()
  r.set("in_flight", 0L)
  r.set("in_flight", r.gauge_value("in_flight") + 1L)
  r.set("in_flight", r.gauge_value("in_flight") + 1L)
  assert_eq(r.gauge_value("in_flight"), 2L)
  r.set("in_flight", r.gauge_value("in_flight") - 1L)
  assert_eq(r.gauge_value("in_flight"), 1L)
}
