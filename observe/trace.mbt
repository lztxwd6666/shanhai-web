///|
/// A W3C trace context: the trace a request belongs to, the span that is its
/// current hop, and the upstream sampling decision.
///
/// This is the propagation carrier between processes. It is plain data, so an
/// integration can copy it, store it, or build it from three literals without
/// depending on the rest of the tracing model.
pub(all) struct Trace {
  /// 32 lowercase hex characters, never all zero.
  trace_id : String
  /// 16 lowercase hex characters, never all zero.
  span_id : String
  /// The W3C `sampled` flag (bit 0 of `trace-flags`).
  sampled : Bool
}

///|
/// Parse a W3C `traceparent` header value.
///
/// Strict on purpose: the version is exactly two lowercase hex digits and not
/// `ff`; version `00` carries exactly four fields, while a future version may
/// carry extra fields (ignored); trace and span ids are lowercase hex of the
/// exact length and are never all zero; flags are two lowercase hex digits and
/// bit 0 is `sampled`. Anything else is `None`, so a malformed header can never
/// silently become a parent context.
pub fn Trace::parse(header : String) -> Trace? {
  let text = header.trim()
  let fields = text.split("-").collect()
  guard fields.length() >= 4 else { return None }
  let version = fields[0]
  guard version.length() == 2 && is_lower_hex(version) else { return None }
  guard version != "ff" else { return None }
  // Version `00` is fixed at four fields; a future version may append fields,
  // which this parser ignores.
  guard version != "00" || fields.length() == 4 else { return None }
  let trace_id = fields[1]
  guard trace_id.length() == 32 && is_lower_hex(trace_id) else { return None }
  guard !is_all_zero(trace_id) else { return None }
  let span_id = fields[2]
  guard span_id.length() == 16 && is_lower_hex(span_id) else { return None }
  guard !is_all_zero(span_id) else { return None }
  let flags = fields[3]
  guard flags.length() == 2 && is_lower_hex(flags) else { return None }
  let low = match hex_digit(flags.code_unit_at(1)) {
    Some(value) => value
    None => return None
  }
  let trace : Trace = {
    trace_id: trace_id.to_owned(),
    span_id: span_id.to_owned(),
    sampled: (low & 1) == 1,
  }
  Some(trace)
}

///|
/// Serialize a trace context as a W3C `traceparent` value.
///
/// The output always uses version `00`, whatever version the context was
/// parsed from, so a downstream hop sees one canonical spelling.
pub fn Trace::to_header(self : Trace) -> String {
  "00-" +
  self.trace_id +
  "-" +
  self.span_id +
  "-" +
  (if self.sampled { "01" } else { "00" })
}

///|
/// The current server span of a request, as written by the tracing layer.
///
/// Reads `extensions["traceparent"]` only. It never falls back to the request
/// headers: that fallback would turn "the tracing layer ran after the reader"
/// into a wrong parent span instead of a visible `None`.
pub fn Trace::of_request(req : @web.Request) -> Trace? {
  match req.extensions().get("traceparent") {
    Some(value) => Trace::parse(value)
    None => None
  }
}

///|
/// Whether every code unit is a lowercase hex digit.
fn is_lower_hex(text : StringView) -> Bool {
  for i in 0..<text.length() {
    match hex_digit(text.code_unit_at(i)) {
      Some(_) => ()
      None => return false
    }
  }
  true
}

///|
/// The numeric value of a lowercase hex code unit.
fn hex_digit(code : UInt16) -> Int32? {
  if code >= 0x30 && code <= 0x39 {
    Some((code - 0x30).to_int())
  } else if code >= 0x61 && code <= 0x66 {
    Some((code - 0x61 + 10).to_int())
  } else {
    None
  }
}

///|
/// Whether an id is the all-zero value the W3C spec declares invalid.
fn is_all_zero(id : StringView) -> Bool {
  for i in 0..<id.length() {
    if id.code_unit_at(i) != 0x30 {
      return false
    }
  }
  true
}
