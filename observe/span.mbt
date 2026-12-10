///|
/// The span kind, one-to-one with the OTLP `SpanKind` enum (0-5).
pub(all) enum SpanKind {
  Unspecified
  Internal
  Server
  Client
  Producer
  Consumer
}

///|
/// The span status.
///
/// OTLP also has an `OK` value, but HTTP semantics only need "error" and
/// "unset"; the variants are not named `Ok`/`Error` so they cannot shadow
/// `Result`.
pub(all) enum SpanStatus {
  Unset
  Failure
}

///|
/// One span attribute value, covering the two OTLP `AnyValue` shapes tracing
/// actually records: string semantic attributes and integer status codes.
pub(all) enum AttributeValue {
  StringValue(String)
  IntValue(Int64)
}

///|
/// One finished-or-in-flight span.
///
/// `parent_span_id` is empty for a root span. The struct is `pub(all)` so a
/// custom exporter or a test can build and inspect spans without going through
/// the encoder.
pub(all) struct Span {
  trace_id : String
  span_id : String
  /// Empty for a root span.
  parent_span_id : String
  name : String
  kind : SpanKind
  sampled : Bool
  start_unix_nano : Int64
  end_unix_nano : Int64
  attributes : Array[(String, AttributeValue)]
  status : SpanStatus
}

///|
/// Start a span.
///
/// With `parent`, the span joins that trace: it inherits `trace_id` and
/// `sampled`, and the parent's span id becomes `parent_span_id`; only a new
/// span id is generated. Without `parent`, a root span starts a new trace and
/// `sample_ratio` decides `sampled` for it, and only for it.
///
/// Returns `None` when the platform cannot supply strong random bytes or when a
/// generated id is all zero. There is no weak-id fallback: a missing RNG means
/// no trace rather than a predictable or duplicated one.
pub fn Span::start(
  name : String,
  parent? : Trace,
  sample_ratio~ : Double = 1.0,
  kind~ : SpanKind = SpanKind::Internal,
) -> Span? {
  match parent {
    Some(parent) =>
      match @util.crypto_random(8) {
        Some(bytes) =>
          if bytes_are_zero(bytes, 0, 8) {
            None
          } else {
            Some({
              trace_id: parent.trace_id,
              span_id: hex_of(bytes, 0, 8),
              parent_span_id: parent.span_id,
              name,
              kind,
              sampled: parent.sampled,
              start_unix_nano: now_unix_nano(),
              end_unix_nano: 0L,
              attributes: [],
              status: SpanStatus::Unset,
            })
          }
        None => None
      }
    None =>
      // One draw serves three purposes: the sampling decision (first 4 bytes,
      // big-endian), the trace id (16 bytes), and the span id (8 bytes).
      match @util.crypto_random(28) {
        Some(bytes) => {
          let draw = (bytes[0].to_uint() << 24) |
            (bytes[1].to_uint() << 16) |
            (bytes[2].to_uint() << 8) |
            bytes[3].to_uint()
          if bytes_are_zero(bytes, 4, 16) || bytes_are_zero(bytes, 20, 8) {
            return None
          }
          Some({
            trace_id: hex_of(bytes, 4, 16),
            span_id: hex_of(bytes, 20, 8),
            parent_span_id: "",
            name,
            kind,
            sampled: decide_sample(sample_ratio, draw),
            start_unix_nano: now_unix_nano(),
            end_unix_nano: 0L,
            attributes: [],
            status: SpanStatus::Unset,
          })
        }
        None => None
      }
  }
}

///|
/// Return a copy of the span with one more attribute.
///
/// Copy-on-write: the attribute array is shared with every holder of the span,
/// so appending in place would mutate a span another caller still owns.
pub fn Span::attribute(
  self : Span,
  key : String,
  value : AttributeValue,
) -> Span {
  let attributes = self.attributes.copy()
  attributes.push((key, value))
  { ..self, attributes, }
}

///|
/// Set the end time and status.
///
/// The end time is clamped to be at least the start time: the only clock
/// available is wall-clock milliseconds, and it can step backwards.
pub fn Span::finish(
  self : Span,
  status~ : SpanStatus = SpanStatus::Unset,
) -> Span {
  let now = now_unix_nano()
  let end = if now < self.start_unix_nano { self.start_unix_nano } else { now }
  { ..self, end_unix_nano: end, status, }
}

///|
/// Whether the sampling ratio, clamped to `[0, 1]`, admits this 32-bit draw.
///
/// `draw` is uniform over `[0, 2^32)`, so comparing it with `ratio * 2^32`
/// gives each root span a `ratio` probability of being sampled. At `ratio =
/// 0.5` the boundary is exactly 2147483648.
fn decide_sample(sample_ratio : Double, draw : UInt32) -> Bool {
  let ratio = if sample_ratio < 0.0 {
    0.0
  } else if sample_ratio > 1.0 {
    1.0
  } else {
    sample_ratio
  }
  draw.to_double() < ratio * 4294967296.0
}

///|
/// Lowercase hex for `count` bytes starting at `start`.
fn hex_of(bytes : Bytes, start : Int32, count : Int32) -> String {
  let digits = "0123456789abcdef"
  let out = @buffer.Buffer()
  let end = start + count
  let mut i = start
  while i < end {
    let byte = bytes[i].to_int()
    out.write_byte(digits[byte / 16].to_byte())
    out.write_byte(digits[byte % 16].to_byte())
    i = i + 1
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Whether every byte of the range is zero.
fn bytes_are_zero(bytes : Bytes, start : Int32, count : Int32) -> Bool {
  let end = start + count
  let mut i = start
  while i < end {
    if bytes[i].to_int() != 0 {
      return false
    }
    i = i + 1
  }
  true
}

///|
test "sampling decision respects ratio bounds" {
  // A ratio of 1 samples every draw, including the largest.
  assert_true(decide_sample(1.0, 0xFFFFFFFFU))
  // A ratio of 0 samples none.
  assert_true(!decide_sample(0.0, 0x0U))
  // The midpoint boundary at ratio 0.5: 2147483647 is in, 2147483648 is out.
  assert_true(decide_sample(0.5, 0x7FFFFFFFU))
  assert_true(!decide_sample(0.5, 0x80000000U))
  // Out-of-range ratios are clamped, not treated as undefined.
  assert_true(!decide_sample(-1.0, 0x0U))
  assert_true(decide_sample(2.0, 0xFFFFFFFFU))
}
