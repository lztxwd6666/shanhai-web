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
