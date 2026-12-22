///|
let access_log_span_key : String = "shanhai.observe.local_server_span"

///|
priv struct AccessLog {
  route : String
  verb : String
  status : Int32
  duration_ms : Int64
  timestamp : Int64
  trace : Trace?
}

///|
/// A request-locality-safe, bounded queue of finished dispatch records.
pub struct AccessLogBuffer {
  priv mut records : Array[AccessLog]
  priv capacity : Int32
  priv mut dropped : UInt64
}

///|
/// Create a queue that stores at most 2048 records (default 256).
pub fn AccessLogBuffer::new(capacity~ : Int32 = 256) -> AccessLogBuffer {
  { records: [], capacity: capacity.max(0).min(2048), dropped: 0UL, }
}

///|
/// Returns the number of new events discarded because the queue was full.
pub fn AccessLogBuffer::dropped(self : AccessLogBuffer) -> UInt64 {
  self.dropped
}

///|
/// Record dispatch completion only for registered patterns at most 256 string
/// units long. Install inside tracing for optional local span correlation.
/// Request data and response bodies are never exported.
pub fn access_logs(buffer : AccessLogBuffer) -> @web.Layer {
  @web.Layer::new("access_logs", (req, next) => {
    guard req.matched_route_pattern() is Some(route) && route.length() <= 256 else {
      return next.call_or_error(req)
    }
    let trace = match req.extensions().get(access_log_span_key) {
      Some(context) => Trace::parse(context)
      None => None
    }
    let verb = observed_method_label(req.verb().text())
    let started = @async.now()
    let response = next.call_or_error(req)
    if buffer.records.length() >= buffer.capacity {
      buffer.dropped += 1UL
    } else {
      buffer.records.push({
        route,
        verb,
        status: response.inner().status().code,
        duration_ms: (@async.now() - started).max(0L),
        timestamp: now_unix_nano(),
        trace,
      })
    }
    response
  })
}
