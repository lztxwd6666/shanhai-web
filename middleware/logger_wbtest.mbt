///|
/// White-box tests for the access log.
///
/// The rendered line is the product here: a collector parses it, an operator
/// reads it, and a detail that leaked into a response would be a security
/// bug. So the tests pin the exact bytes of the line, not just that
/// something was logged.
///
/// The logger writes through a private sink so a test can capture the line
/// without a public sink API; the middleware's public surface stays what it
/// was.

///|
/// A request the logger can render.
fn log_request(target : String) -> @web.Request {
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target~,
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
}

///|
/// A response with the given status.
fn log_response(code : Int32) -> @web.Response {
  @web.Response::text("ok").status(code)
}

///|
/// The rendered text line, with no request id and no error detail.
fn text_line(
  req : @web.Request,
  response : @web.Response,
  request_id : String?,
  error_detail : String?,
) -> String {
  render_text(req, response, 3L, Some(31L), request_id, error_detail)
}

///|
/// The rendered JSON line, with no request id and no error detail.
fn json_line(
  req : @web.Request,
  response : @web.Response,
  request_id : String?,
  error_detail : String?,
) -> String {
  render_json(req, response, 3L, Some(31L), request_id, error_detail)
}

///|
test "text line without detail is byte-identical" {
  let line = text_line(
    log_request("/x"),
    log_response(200),
    Some("abc123"),
    None,
  )
  assert_eq(line, "GET /x 200 3ms 31B id=abc123")
}

///|
test "text line appends escaped error" {
  let line = text_line(
    log_request("/x"),
    log_response(500),
    Some("abc123"),
    Some("secret detail"),
  )
  assert_eq(line, "GET /x 500 3ms 31B id=abc123 error=secret detail")
}

///|
test "json line without detail is byte-identical" {
  let line = json_line(
    log_request("/x"),
    log_response(200),
    Some("abc123"),
    None,
  )
  assert_eq(
    line, "{\"method\":\"GET\",\"path\":\"/x\",\"status\":200,\"duration_ms\":3,\"bytes\":31,\"request_id\":\"abc123\"}",
  )
}

///|
test "json line appends escaped error" {
  let line = json_line(
    log_request("/x"),
    log_response(500),
    Some("abc123"),
    Some("secret detail"),
  )
  assert_eq(
    line, "{\"method\":\"GET\",\"path\":\"/x\",\"status\":500,\"duration_ms\":3,\"bytes\":31,\"request_id\":\"abc123\",\"error\":\"secret detail\"}",
  )
}

///|
test "escaping matrix covers quote backslash lf cr tab and controls" {
  let detail = "a\"b\\c\nd\re\tf\u{1}g\u{85}h"
  let line = text_line(
    log_request("/x"),
    log_response(500),
    Some("abc123"),
    Some(detail),
  )
  assert_true(line.contains("\\\""))
  assert_true(line.contains("\\\\"))
  assert_true(line.contains("\\n"))
  assert_true(line.contains("\\r"))
  assert_true(line.contains("\\t"))
  assert_true(line.contains("\\u0001"))
  assert_true(line.contains("\\u0085"))
  // The line stays one line: no raw break survived.
  assert_false(line.contains("\n"))
  assert_false(line.contains("\r"))
  assert_false(line.contains("\t"))
  assert_false(line.contains("\u{1}"))
  assert_false(line.contains("\u{85}"))
}

///|
test "a request id with a newline is escaped" {
  let line = text_line(log_request("/x"), log_response(200), Some("a\nb"), None)
  assert_true(line.contains("id=a\\nb"))
  assert_false(line.contains("\n"))
}

///|
test "json path with control char is escaped" {
  // A dot segment makes the target uncanonicalizable, so the path stays raw
  // and reaches the logger with the control character in it.
  let line = json_line(
    log_request("/../a\u{85}"),
    log_response(200),
    Some("abc123"),
    None,
  )
  assert_true(line.contains("\\u0085"))
  assert_false(line.contains("\u{85}"))
}

///|
async test "include_request_id false suppresses id" {
  let captured = Ref("")
  let config = LoggerConfig::{
    enabled: true,
    format: Text,
    include_size: true,
    include_request_id: false,
    include_error_details: false,
  }
  let layer = logger_with_emit(config, fn(line) { captured.val = line })
  let req = log_request("/x")
  req.extensions().set("request-id", "abc123")
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 200)
  assert_false(captured.val.contains(" id="))
  assert_false(captured.val.contains("abc123"))
}

///|
async test "empty request id is treated as missing" {
  let captured = Ref("")
  let layer = logger_with_emit(LoggerConfig::default(), fn(line) {
    captured.val = line
  })
  let req = log_request("/x")
  req.extensions().set("request-id", "")
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 200)
  assert_false(captured.val.contains(" id="))
}

///|
async test "missing request id is omitted" {
  let captured = Ref("")
  let layer = logger_with_emit(LoggerConfig::default(), fn(line) {
    captured.val = line
  })
  let req = log_request("/x")
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 200)
  assert_false(captured.val.contains(" id="))
}

///|
async test "json includes request id when enabled" {
  let captured = Ref("")
  let layer = logger_with_emit(LoggerConfig::default().json(), fn(line) {
    captured.val = line
  })
  let req = log_request("/x")
  req.extensions().set("request-id", "abc123")
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 200)
  assert_true(captured.val.contains(",\"request_id\":\"abc123\""))
}

///|
/// An app whose only route fails with the given error, behind the logger.
fn failing_app(
  config : LoggerConfig,
  emit : (String) -> Unit,
  error : Error,
) -> @web.App raise {
  let app = @web.App::new().wrap(logger_with_emit(config, emit))
  app.get("/x", _ => raise error) catch {
    _ => fail("route")
  }
}

///|
async test "app handle logs internal detail in text" {
  let captured = Ref("")
  let app = failing_app(
    LoggerConfig::default().with_error_details(),
    fn(line) { captured.val = line },
    @web.HttpError::Internal("secret detail"),
  )
  let req = log_request("/x")
  req.extensions().set("request-id", "abc123")
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 500)
  assert_eq(
    @utf8.decode_lossy(res.inner().body().bytes_of()),
    "internal server error",
  )
  assert_true(captured.val.contains(" id=abc123 error=secret detail"))
}

///|
async test "app handle logs internal detail in json" {
  let captured = Ref("")
  let app = failing_app(
    LoggerConfig::default().json().with_error_details(),
    fn(line) { captured.val = line },
    @web.HttpError::Internal("secret detail"),
  )
  let req = log_request("/x")
  req.extensions().set("request-id", "abc123")
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 500)
  assert_false(
    @utf8.decode_lossy(res.inner().body().bytes_of()).contains("secret detail"),
  )
  assert_true(captured.val.contains("\"status\":500"))
  assert_true(captured.val.contains("\"request_id\":\"abc123\""))
  assert_true(captured.val.contains("\"error\":\"secret detail\""))
}

///|
async test "app handle omits error for forbidden" {
  let captured = Ref("")
  let app = failing_app(
    LoggerConfig::default(),
    fn(line) { captured.val = line },
    @web.HttpError::Forbidden("nope"),
  )
  let req = log_request("/x")
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 403)
  assert_false(captured.val.contains(" error="))
}

///|
async test "app handle omits error for forbidden in json" {
  let captured = Ref("")
  let app = failing_app(
    LoggerConfig::default().json(),
    fn(line) { captured.val = line },
    @web.HttpError::Forbidden("nope"),
  )
  let req = log_request("/x")
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 403)
  assert_false(captured.val.contains("\"error\""))
}

///|
async test "app handle omits detail key on 4xx" {
  let captured = Ref("")
  // The logger is outermost. An inner layer writes the detail key itself and
  // then answers 403: a failure status alone must not put an error on the
  // line, and neither must the key being present.
  let app = @web.App::new()
  let app = app.wrap(
    logger_with_emit(LoggerConfig::default(), fn(line) { captured.val = line }),
  )
  let app = app.wrap(
    @web.Layer::new("detail", (req, next) => {
      req.extensions().set(@web.ERROR_DETAIL_KEY, "should not be logged")
      next.call_or_error(req)
    }),
  )
  let app = app.get("/x", _ => @web.Response::text("ok").status(403)) catch {
    _ => fail("route")
  }
  let req = log_request("/x")
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 403)
  // The key really is there: the logger could have read it, and did not
  // because the response is not a server-side failure.
  assert_eq(
    req.extensions().get(@web.ERROR_DETAIL_KEY),
    Some("should not be logged"),
  )
  assert_false(captured.val.contains(" error="))
  assert_false(captured.val.contains("should not be logged"))
}

///|
async test "app handle omits error for 500 without detail key" {
  let captured = Ref("")
  let app = @web.App::new()
  let app = app.wrap(
    logger_with_emit(LoggerConfig::default(), fn(line) { captured.val = line }),
  )
  let app = app.get("/x", _ => @web.Response::text("boom").status(500)) catch {
    _ => fail("route")
  }
  let req = log_request("/x")
  let res = app.handle(req)
  assert_eq(res.inner().status().code, 500)
  assert_false(captured.val.contains(" error="))
}

///|
async test "logger reports declared stream length without driving the producer" {
  let lines = []
  let produced = Ref(false)
  let app = @web.App::new()
    .wrap(
      logger_with_emit(LoggerConfig::default().json(), fn(s) { lines.push(s) }),
    )
    .get("/sized", _ => {
      @web.Response::stream(_ => produced.val = true, length=4294967297L)
    })
    .get("/unknown", _ => @web.Response::stream(_ => produced.val = true))
  let sized = app.handle(log_request("/sized"))
  let unknown = app.handle(log_request("/unknown"))
  assert_eq(sized.stream_length(), Some(4294967297L))
  assert_true(unknown.is_streaming())
  assert_false(produced.val)
  assert_eq(lines.length(), 2)
  assert_true(lines[0].contains("\"bytes\":4294967297"))
  assert_false(lines[1].contains("\"bytes\":"))
}

///|
async test "text logger distinguishes an unknown stream size from an empty body" {
  let lines = []
  let app = @web.App::new()
    .wrap(logger_with_emit(LoggerConfig::default(), fn(s) { lines.push(s) }))
    .get("/stream", _ => @web.Response::stream(_ => ()))
    .get("/empty", _ => @web.Response::text(""))
    .get("/known", _ => @web.Response::stream(_ => (), length=512L))
  for path in ["/stream", "/empty", "/known"] {
    let _ = app.handle(log_request(path))
  }
  assert_true(lines[0].has_suffix("ms"))
  assert_true(lines[1].has_suffix(" 0B"))
  assert_true(lines[2].has_suffix(" 512B"))
}

///|
test "both log formats keep Unicode line separators escaped" {
  let req = log_request("/notes")
  let detail = Some("first\u{2028}second\u{2029}third")
  let res = log_response(500)
  for
    line in [
      text_line(req, res, None, detail),
      json_line(req, res, None, detail),
    ] {
    assert_true(line.contains("first\\u2028second\\u2029third"))
  }
}

///|
async test "suppressing response size also covers a sized stream" {
  let config = LoggerConfig::{
    enabled: true,
    format: Json,
    include_size: false,
    include_request_id: false,
    include_error_details: false,
  }
  let captured = Ref("")
  let app = @web.App::new()
    .wrap(logger_with_emit(config, fn(line) { captured.val = line }))
    .get("/x", _ => @web.Response::stream(_ => (), length=512L))
  let _ = app.handle(log_request("/x"))
  assert_false(captured.val.contains("\"bytes\""))
}

///|
test "text logger preserves the canonical path, omits the query and escapes separators" {
  let req = log_request("/café?draft=yes")
  let line = text_line(req, log_response(200), Some("café\u{2028}notes"), None)
  assert_eq(line, "GET /caf%C3%A9 200 3ms 31B id=café\\u2028notes")
}

///|
async test "default access logs never include raw failure details" {
  for config in [LoggerConfig::default(), LoggerConfig::default().json()] {
    let line = Ref("")
    let app = failing_app(
      config,
      fn(value) { line.val = value },
      @web.HttpError::Internal("private database detail"),
    )
    let response = app.handle(log_request("/x"))
    assert_eq(response.inner().status().code, 500)
    assert_true(line.val.contains("500"))
    assert_false(line.val.contains("private database detail"))
  }
}
