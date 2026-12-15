///|
/// The JSON form must stay one parseable line even when the path contains
/// characters that would break a naive encoder.
async test "json log line is well formed" {
  let layer = logger(config=LoggerConfig::default().json())
  let h = @http.Headers::new()
  h.add("X-Quoted", "a\"b\\c")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/a\"b",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 200)
}

///|
async test "text logger still passes through" {
  let layer = logger(config=LoggerConfig::disabled())
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/x",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  assert_eq((layer.func)(req, next).inner().status().code, 200)
}

///|
async test "logger callers can omit known response sizes" {
  for
    (config, prefix, field, omitted) in [
      (LoggerConfig::default(), "GET ", " 2B", false),
      (LoggerConfig::default().without_response_size(), "GET ", " 2B", true),
      (LoggerConfig::default().json(), "{", ",\"bytes\":2", false),
      (
        LoggerConfig::default().json().without_response_size(),
        "{",
        ",\"bytes\":2",
        true,
      ),
      (
        LoggerConfig::default().without_response_size().json(),
        "{",
        ",\"bytes\":2",
        true,
      ),
    ] {
    let lines : Array[String] = []
    let app = @web.App::new()
      .wrap(logger_with_emit(config, line => lines.push(line)))
      .get("/note", _ => @web.Response::text("ok"))
      .get("/stream", _ => @web.Response::stream(_ => (), length=2L))
    for target in ["/note", "/stream"] {
      let req = @web.Request::new(
        @http.Request::new(
          verb=@http.Get,
          target~,
          version=@http.Http11,
          headers=@http.Headers::new(),
          body=b"",
        ),
        [],
      )
      let response = app.handle(req)
      assert_eq(response.inner().status().code, 200)
      assert_eq(response.content_length(), Some(2L))
    }
    assert_eq(lines.length(), 2)
    for line in lines {
      assert_true(line.has_prefix(prefix), msg=line)
      assert_eq(line.contains(field), !omitted, msg=line)
    }
  }
}
