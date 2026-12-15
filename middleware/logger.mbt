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
  /// Include the request id from the request extensions, when there is one.
  ///
  /// The framework does not generate request ids. An application layer writes
  /// one into the extensions; this reads it back. An empty id counts as
  /// absent.
  include_request_id : Bool
}

///|
pub fn LoggerConfig::default() -> LoggerConfig {
  { enabled: true, format: Text, include_size: true, include_request_id: true, }
}

///|
pub fn LoggerConfig::disabled() -> LoggerConfig {
  {
    enabled: false,
    format: Text,
    include_size: false,
    include_request_id: false,
  }
}

///|
/// Switch to JSON lines.
pub fn LoggerConfig::json(self : LoggerConfig) -> LoggerConfig {
  { ..self, format: Json, }
}

///|
/// Build the access-log middleware.
///
/// The handler stack is a `Middleware = async (Request, Service) -> Response`.
pub fn logger(config~ : LoggerConfig = LoggerConfig::default()) -> @web.Layer {
  logger_with_emit(config, fn(line) { println(line) })
}

///|
/// The logger, with the line sink as a parameter.
///
/// The sink is where a finished line goes. It is private because nothing
/// outside this package needs to replace it, and a public sink type would be
/// an API to keep stable for a use case that has not arrived. `emit` receives
/// one whole line, without the trailing newline.
fn logger_with_emit(
  config : LoggerConfig,
  emit : (String) -> Unit,
) -> @web.Layer {
  @web.Layer::new("logger", (req, next) => {
    if !config.enabled {
      return next.call_or_error(req)
    }
    let started = @util.now_millis()
    let response = next.call_or_error(req)
    let elapsed = @util.now_millis() - started
    let request_id = if config.include_request_id {
      match req.extensions().get("request-id") {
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
    // The detail of a server-side failure, recorded by the framework where the
    // error became a response. It is here, and only here: a client never sees
    // it, and a response that is not a failure has none.
    let error_detail = if response.inner().status().code >= 500 {
      req.extensions().get(@web.ERROR_DETAIL_KEY)
    } else {
      None
    }
    let line = match config.format {
      Text =>
        render_text(req, response, elapsed, size, request_id, error_detail)
      Json =>
        render_json(req, response, elapsed, size, request_id, error_detail)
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
