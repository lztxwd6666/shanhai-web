///|
/// The output format of the access log.
#derive(Eq, Debug)
pub(all) enum Format {
  /// A human line: `GET /x 200 3ms 31B`.
  Text
  /// One JSON object per line, for a log collector.
  Json
}

///|
/// Access logging.
///
/// `Text` is for a person reading a terminal; `Json` is for a collector that
/// parses fields. Both carry the same information, so switching formats is a
/// configuration change, not a code change.
pub struct LoggerConfig {
  /// Whether to log requests at all.
  enabled : Bool
  /// Output format.
  format : Format
  /// Include the response size when known.
  include_size : Bool
  /// Include the request id from request extensions when present.
  include_request_id : Bool
  /// Include raw internal server-error messages in the log. Opt-in only.
  include_error_details : Bool
}

///|
pub fn LoggerConfig::default() -> LoggerConfig {
  {
    enabled: true,
    format: Text,
    include_size: true,
    include_request_id: true,
    include_error_details: false,
  }
}

///|
pub fn LoggerConfig::disabled() -> LoggerConfig {
  {
    enabled: false,
    format: Text,
    include_size: false,
    include_request_id: false,
    include_error_details: false,
  }
}

///|
/// Switch to JSON lines.
pub fn LoggerConfig::json(self : LoggerConfig) -> LoggerConfig {
  { ..self, format: Json, }
}

///|
/// Omit the response size from both log formats without changing the response.
pub fn LoggerConfig::without_response_size(self : LoggerConfig) -> LoggerConfig {
  { ..self, include_size: false, }
}

///|
/// Opt into raw 5xx diagnostic messages. Enable this only if application
/// errors are already safe for the configured log destination.
pub fn LoggerConfig::with_error_details(self : LoggerConfig) -> LoggerConfig {
  { ..self, include_error_details: true, }
}

///|
/// Build the access-log middleware.
///
/// The handler stack is a `Middleware = async (Request, Service) -> Response`.
pub fn logger(config~ : LoggerConfig = LoggerConfig::default()) -> @web.Layer {
  logger_with_emit(config, fn(line) { println(line) })
}

///|
/// Send each complete log line (without a trailing newline) to an application
/// sink. Keep this synchronous callback non-blocking in the request task.
pub fn logger_with_emit(
  config : LoggerConfig,
  emit : (String) -> Unit,
) -> @web.Layer {
  logger_layer(config, emit, include_trace_context=false)
}

///|
/// Log the validated trace and span IDs active on entry to the logger.
/// Wrap tracing first. Never read IDs directly from a request header.
pub fn logger_with_trace_context(
  config~ : LoggerConfig = LoggerConfig::default(),
  emit~ : (String) -> Unit = fn(line) { println(line) },
) -> @web.Layer {
  logger_layer(config, emit, include_trace_context=true)
}

///|
fn logger_layer(
  config : LoggerConfig,
  emit : (String) -> Unit,
  include_trace_context~ : Bool,
) -> @web.Layer {
  @web.Layer::new("logger", (req, next) => {
    if !config.enabled {
      return next.call_or_error(req)
    }
    let trace = if include_trace_context {
      @observe.Trace::of_request(req)
    } else {
      None
    }
    let started = @async.now()
    let response = next.call_or_error(req)
    let elapsed = @async.now() - started
    let request_id = if config.include_request_id {
      match req.extensions().get(request_id_key) {
        Some(id) => if id == "" { None } else { Some(id) }
        None => None
      }
    } else {
      None
    }
    // This is the representation length at dispatch, not a count of bytes
    // written to the socket. A stream has no in-memory body to measure.
    let size = if !config.include_size {
      None
    } else if response.is_streaming() {
      response.stream_length()
    } else {
      response.content_length()
    }
    // Do not expose internal strings (which may contain user data or raw
    // backend diagnostics) to log collectors by default.
    let error_detail = if config.include_error_details &&
      response.inner().status().code >= 500 {
      req.extensions().get(@web.ERROR_DETAIL_KEY)
    } else {
      None
    }
    let line = match config.format {
      Text =>
        render_text(
          req,
          response,
          elapsed,
          size,
          request_id,
          error_detail,
          trace?,
        )
      Json =>
        render_json(
          req,
          response,
          elapsed,
          size,
          request_id,
          error_detail,
          trace?,
        )
    }
    emit(line)
    response
  })
}

///|
fn render_text(
  req : @web.Request,
  response : @web.Response,
  elapsed : Int64,
  size : Int64?,
  request_id : String?,
  error_detail : String?,
  trace? : @observe.Trace,
) -> String {
  let line = @buffer.Buffer()
  write_escaped(line, req.verb().text())
  line.write_string_utf8(" ")
  write_escaped(line, req.path())
  line.write_string_utf8(" ")
  line.write_string_utf8(response.inner().status().code.to_string())
  line.write_string_utf8(" ")
  line.write_string_utf8(elapsed.to_string())
  line.write_string_utf8("ms")
  match size {
    Some(n) => {
      line.write_string_utf8(" ")
      line.write_string_utf8(n.to_string())
      line.write_string_utf8("B")
    }
    None => ()
  }
  match request_id {
    Some(id) => {
      line.write_string_utf8(" id=")
      write_escaped(line, id)
    }
    None => ()
  }
  match error_detail {
    Some(detail) => {
      line.write_string_utf8(" error=")
      write_escaped(line, detail)
    }
    None => ()
  }
  if trace is Some(context) {
    line.write_string_utf8(" trace_id=")
    line.write_string_utf8(context.trace_id)
    line.write_string_utf8(" span_id=")
    line.write_string_utf8(context.span_id)
  }
  @utf8.decode_lossy(line.to_bytes())
}

///|
/// One JSON object; values are escaped so a quote in a path cannot break the
/// line a collector parses.
fn render_json(
  req : @web.Request,
  response : @web.Response,
  elapsed : Int64,
  size : Int64?,
  request_id : String?,
  error_detail : String?,
  trace? : @observe.Trace,
) -> String {
  let out = @buffer.Buffer()
  out.write_string_utf8("{\"method\":\"")
  write_escaped(out, req.verb().text())
  out.write_string_utf8("\",\"path\":\"")
  write_escaped(out, req.path())
  out.write_string_utf8("\",\"status\":")
  out.write_string_utf8(response.inner().status().code.to_string())
  out.write_string_utf8(",\"duration_ms\":")
  out.write_string_utf8(elapsed.to_string())
  match size {
    Some(n) => {
      out.write_string_utf8(",\"bytes\":")
      out.write_string_utf8(n.to_string())
    }
    None => ()
  }
  match request_id {
    Some(id) => {
      out.write_string_utf8(",\"request_id\":\"")
      write_escaped(out, id)
      out.write_string_utf8("\"")
    }
    None => ()
  }
  match error_detail {
    Some(detail) => {
      out.write_string_utf8(",\"error\":\"")
      write_escaped(out, detail)
      out.write_string_utf8("\"")
    }
    None => ()
  }
  if trace is Some(context) {
    out.write_string_utf8(",\"trace_id\":\"")
    out.write_string_utf8(context.trace_id)
    out.write_string_utf8("\",\"span_id\":\"")
    out.write_string_utf8(context.span_id)
    out.write_string_utf8("\"")
  }
  out.write_string_utf8("}")
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Write a string with the characters that would break a log line escaped.
///
/// Escape quotes, backslashes, control characters and Unicode line separators
/// so one request stays one line. Ordinary text is written byte for byte.
fn write_escaped(out : @buffer.Buffer, s : StringView) -> Unit {
  for c in s {
    match c {
      '"' => out.write_string_utf8("\\\"")
      '\\' => out.write_string_utf8("\\\\")
      '\n' => out.write_string_utf8("\\n")
      '\r' => out.write_string_utf8("\\r")
      '\t' => out.write_string_utf8("\\t")
      _ =>
        if c.is_control() || c == '\u{2028}' || c == '\u{2029}' {
          write_unicode_escape(out, c.to_int())
        } else {
          out.write_char_utf8(c)
        }
    }
  }
}

///|
/// The hex digits, lowercase, for a `\uXXXX` escape.
const HEX_DIGITS : String = "0123456789abcdef"

///|
/// Write a control character as `\uXXXX`, four lowercase hex digits.
///
/// The code point is written out in full rather than shortened, so the escape
/// is the same length for every control character.
fn write_unicode_escape(out : @buffer.Buffer, code : Int32) -> Unit {
  out.write_string_utf8("\\u")
  for shift in [12, 8, 4, 0] {
    out.write_byte(HEX_DIGITS[(code >> shift) & 0xF].to_byte())
  }
}
