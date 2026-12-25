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
  mut exemplar : (Trace, Int64)?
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
  /// Finite upper bounds, ascending. The implicit +Inf bucket has no bound here.
  bounds : Array[Int64]
  /// Count per bucket, including the +Inf bucket at the end.
  counts : Array[UInt64]
  mut total : UInt64
  mut sum : Int64
  mut exemplar : (Trace, Int64, Int64)?
  // OTLP cumulative sums require nonnegative sample history.
  priv mut has_negative_sample : Bool
}

///|
/// Built-in finite latency bucket bounds in milliseconds.
let default_latency_buckets : Array[Int64] = [
  1L, 5L, 10L, 25L, 50L, 100L, 250L, 500L, 1000L, 2500L, 5000L,
]

///|
/// A copy of the built-in finite latency bucket bounds in milliseconds.
/// Pass custom bounds to Registry::observe; edits here do not change defaults.
pub let latency_buckets : Array[Int64] = default_latency_buckets.copy()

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
  self.add(name, 1UL, labels~)
}

///|
/// Increment by one and opt into trace correlation for this series.
/// Keep only the latest sampled, valid trace/span pair and measurement time.
/// Unsampled or invalid contexts are ordinary increments. Prometheus output
/// is unchanged; OTLP exporters can include the retained exemplar.
pub fn Registry::inc_with_exemplar(
  self : Registry,
  name : String,
  trace : Trace,
  labels~ : String = "",
) -> Unit {
  self.add_counter(name, 1UL, labels, sampled_exemplar(trace))
}

///|
fn sampled_exemplar(trace : Trace) -> (Trace, Int64)? {
  if trace.sampled &&
    trace.trace_id.length() == 32 &&
    trace.span_id.length() == 16 &&
    Trace::parse(trace.to_header()) is Some(valid) {
    Some((valid, now_unix_nano()))
  } else {
    None
  }
}

///|
pub fn Registry::add(
  self : Registry,
  name : String,
  delta : UInt64,
  labels~ : String = "",
) -> Unit {
  self.add_counter(name, delta, labels, None)
}

///|
fn Registry::add_counter(
  self : Registry,
  name : String,
  delta : UInt64,
  labels : String,
  exemplar : (Trace, Int64)?,
) -> Unit {
  for c in self.counters {
    if c.name == name && c.labels == labels {
      c.value = c.value + delta
      if exemplar is Some(_) {
        c.exemplar = exemplar
      }
      return
    }
  }
  self.counters.push({ name, labels, value: delta, exemplar, })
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
/// Add a signed delta to one gauge and return its updated value.
/// A missing name and label set starts at zero.
pub fn Registry::add_gauge(
  self : Registry,
  name : String,
  delta : Int64,
  labels~ : String = "",
) -> Int64 {
  for g in self.gauges {
    if g.name == name && g.labels == labels {
      g.value = g.value + delta
      return g.value
    }
  }
  self.gauges.push({ name, labels, value: delta, })
  delta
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
/// Bounds are sorted and deduplicated without modifying the caller's array.
/// Subsequent observations for the same name and labels keep those bounds.
/// A negative sample suppresses this series' OTLP sum for its lifetime;
/// the local sum and Prometheus rendering still include every sample.
pub fn Registry::observe(
  self : Registry,
  name : String,
  value : Int64,
  labels~ : String = "",
  bounds~ : Array[Int64] = default_latency_buckets,
) -> Unit {
  self.observe_histogram(name, value, labels, bounds, None)
}

///|
/// Record a histogram observation and optionally retain it as the latest
/// sampled OTLP exemplar. Values use the same Int64 units and bucket
/// semantics as observe; plain and unsampled observations preserve the sample.
pub fn Registry::observe_with_exemplar(
  self : Registry,
  name : String,
  value : Int64,
  trace : Trace,
  labels~ : String = "",
  bounds~ : Array[Int64] = default_latency_buckets,
) -> Unit {
  let sample = sampled_exemplar(trace).map(pair => (pair.0, pair.1, value))
  self.observe_histogram(name, value, labels, bounds, sample)
}

///|
fn Registry::observe_histogram(
  self : Registry,
  name : String,
  value : Int64,
  labels : String,
  bounds : Array[Int64],
  exemplar : (Trace, Int64, Int64)?,
) -> Unit {
  for h in self.histograms {
    if h.name == name && h.labels == labels {
      h.record(value)
      if exemplar is Some(_) {
        h.exemplar = exemplar
      }
      return
    }
  }
  // Both Prometheus and OTLP require strictly increasing bucket bounds.
  let sorted = bounds.copy()
  sorted.sort()
  sorted.dedup()
  let h : Histogram = {
    name,
    labels,
    bounds: sorted,
    // One extra bucket for +Inf.
    counts: Array::make(sorted.length() + 1, 0UL),
    total: 0UL,
    sum: 0L,
    exemplar,
    has_negative_sample: false,
  }
  h.record(value)
  self.histograms.push(h)
}

///|
fn Histogram::record(self : Histogram, value : Int64) -> Unit {
  self.total = self.total + 1UL
  self.sum = self.sum + value
  if value < 0L {
    self.has_negative_sample = true
  }
  // Stop at the first matching bound. A recorded series' public bounds
  // array can be edited in place, so a binary search would not be equivalent.
  for i, bound in self.bounds {
    if value <= bound {
      self.counts[i] = self.counts[i] + 1UL
      return
    }
  }
  let last = self.counts.length() - 1
  self.counts[last] = self.counts[last] + 1UL
}

///|
/// A copy of a histogram's bucket counts, or None if that series is absent.
pub fn Registry::histogram(
  self : Registry,
  name : String,
  labels~ : String = "",
) -> Array[UInt64]? {
  self.find_histogram(name, labels).map(h => h.counts.copy())
}

///|
/// A detached histogram for this name and label set, or None if absent.
/// The returned bounds and per-bucket counts are independent copies, and
/// total and sum reflect the moment of this call. Counts are not cumulative:
/// the last count is the implicit +Inf bucket, with no matching finite bound.
pub fn Registry::histogram_snapshot(
  self : Registry,
  name : String,
  labels~ : String = "",
) -> Histogram? {
  self
  .find_histogram(name, labels)
  .map(h => {
    ..h,
    bounds: h.bounds.copy(),
    counts: h.counts.copy(),
    exemplar: None,
  })
}

///|
fn Registry::find_histogram(
  self : Registry,
  name : String,
  labels : String,
) -> Histogram? {
  for h in self.histograms {
    if h.name == name && h.labels == labels {
      return Some(h)
    }
  }
  None
}

///|
/// Render the registry in Prometheus text exposition format 0.0.4.
pub fn Registry::render_prometheus(self : Registry) -> String {
  let out = @buffer.Buffer()
  render_families(out, "counter", self.counters, c => c.name, c => {
    render_scalar(out, c.name, c.labels, c.value.to_string())
  })
  render_families(out, "gauge", self.gauges, g => g.name, g => {
    render_scalar(out, g.name, g.labels, g.value.to_string())
  })
  render_families(out, "histogram", self.histograms, h => h.name, h => {
    render_histogram(out, h)
  })
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Prometheus requires a single TYPE line before a family's samples, with all
/// its series contiguous. Group only at scrape time, in first-seen order.
fn[T] render_families(
  out : @buffer.Buffer,
  kind : String,
  series : Array[T],
  name_of : (T) -> String,
  render : (T) -> Unit,
) -> Unit {
  let groups : Map[String, Array[T]] = Map([])
  for item in series {
    groups.get_or_init(name_of(item), () => []).push(item)
  }
  for name, items in groups {
    out.write_string_utf8("# TYPE ")
    out.write_string_utf8(name)
    out.write_string_utf8(" ")
    out.write_string_utf8(kind)
    out.write_string_utf8("\n")
    for item in items {
      render(item)
    }
  }
}

///|
fn render_scalar(
  out : @buffer.Buffer,
  name : String,
  labels : String,
  value : String,
) -> Unit {
  out.write_string_utf8(name)
  out.write_string_utf8(with_labels(labels))
  out.write_string_utf8(" ")
  out.write_string_utf8(value)
  out.write_string_utf8("\n")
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
/// Count replies by bounded method and status class, mapping extension
/// methods to OTHER as in wire metrics and OTLP access logs. Track active
/// dispatches and stream producers without a gauge slot during handoff.
pub fn metrics(registry : Registry) -> @web.Layer {
  metrics_layer(registry, count_routes=false)
}

///|
/// Like metrics, additionally count responses by registered route pattern and
/// status class. Install this instead of metrics, not alongside it.
pub fn metrics_with_route_counts(registry : Registry) -> @web.Layer {
  metrics_layer(registry, count_routes=true)
}

///|
fn metrics_layer(registry : Registry, count_routes~ : Bool) -> @web.Layer {
  @web.Layer::new("metrics", (req, next) => {
    let started = @async.now()
    let mut measure_at_stream_exit = false
    registry.change_active(1L)
    defer {
      registry.change_active(-1L)
      if !measure_at_stream_exit {
        record_duration(registry, started)
      }
    }
    let response = next.call_or_error(req)
    let status = response.inner().status()
    let class = (status.code / 100).to_string() + "xx"
    let verb = observed_method_label(req.verb().text())
    registry.inc(
      "shanhai_requests_total",
      labels="method=\"\{verb}\",status=\"\{class}\"",
    )
    if count_routes && req.matched_route_pattern() is Some(pattern) {
      let route = escape_metric_label_value(pattern)
      registry.inc(
        "shanhai_route_requests_total",
        labels="route=\"\{route}\",status=\"\{class}\"",
      )
    }
    // Drivers skip the producer for HEAD and bodyless statuses. Finish those
    // at dispatch, retaining the response metadata for the wire.
    guard req.verb() != @http.Head &&
      status.allows_body() &&
      response.take_stream() is Some(produce) else {
      return response
    }
    // The driver may fail to write the head and never enter the producer. A
    // producer owns a gauge slot only after it starts; its latency still spans
    // the entire request, including the handler and handoff.
    measure_at_stream_exit = true
    response.with_stream(async fn(sink) {
      registry.change_active(1L)
      defer {
        registry.change_active(-1L)
        record_duration(registry, started)
      }
      produce(sink)
    })
  })
}

///|
/// Escape a quoted Prometheus label value.
fn escape_metric_label_value(value : StringView) -> String {
  let out = @buffer.Buffer()
  for c in value {
    match c {
      '\\' => out.write_string_utf8("\\\\")
      '"' => out.write_string_utf8("\\\"")
      '\n' => out.write_string_utf8("\\n")
      _ => out.write_char_utf8(c)
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Gauge updates are synchronous so interleaved requests cannot lose changes.
fn Registry::change_active(self : Registry, delta : Int64) -> Unit {
  ignore(self.add_gauge("shanhai_requests_in_flight", delta))
}

///|
/// Use the event loop's timer clock for intervals, not the Unix timestamp
/// used for OTLP data points.
fn record_duration(registry : Registry, started : Int64) -> Unit {
  let raw = @async.now() - started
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
  let prefix = labels.trim_end(chars=" \t")
  if labels.length() == 0 {
    "{le=\"" + bound + "\"}"
  } else if prefix.has_suffix(",") {
    // Prometheus text permits a trailing separator in a label list.
    "{\{prefix}le=\"\{bound}\"}"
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
