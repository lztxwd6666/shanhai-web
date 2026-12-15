///|
async test "request fixtures dispatch through route parameters and middleware" {
  let app = @web.App::new().post("/items/{id}", req => {
    let count : Int32 = req.json()
    assert_eq(req.param("id"), Some("42"))
    assert_eq(req.query_or("view", ""), "summary")
    assert_eq(req.header("Content-Type"), Some("application/json"))
    assert_eq(req.inner().headers().get_all("X-Input"), ["first", "second"])
    @web.Response::json(count + 1).set_cookie("a=1").set_cookie("b=2")
  })
  let app = app.wrap(
    @web.Layer::new("mark", (req, next) => {
      next.call_or_error(req).header("X-Test", "middleware ran")
    }),
  )
  let initial = TestRequest::new(@http.Post, "/items/42?view=summary")
  let request = initial
    .with_header("X-Input", "first")
    .with_header_line("X-Input", "second")
    .with_json(@json.parse("6"))
  assert_eq(initial.headers.get("X-Input"), None)
  let result = request.send(app)
  assert_eq(result.status(), 200)
  assert_eq(result.header("x-test"), Some("middleware ran"))
  assert_eq(result.header_values("set-cookie"), ["a=1", "b=2"])
  assert_eq(result.json(), @json.parse("7"))
  assert_eq(request.send(app).body(), b"7")
}

///|
async test "HEAD never runs a response producer" {
  let calls = Ref(0)
  let app = @web.App::new().get("/", _ => {
    @web.Response::stream(
      async fn(sink) {
        calls.val += 1
        @web.BodySink::write(sink, b"hello")
        @web.BodySink::end(sink)
      },
      length=5L,
    )
  })
  let head = TestRequest::new(@http.Head, "/").send(app, max_response_bytes=0)
  assert_eq(head.status(), 200)
  assert_eq(head.body(), b"")
  assert_eq(calls.val, 0)
  let get = TestRequest::new(@http.Get, "/").send(app, max_response_bytes=5)
  assert_eq(get.text(), "hello")
  assert_eq(calls.val, 1)
}

///|
async test "both buffered and streaming bodies have a capture limit" {
  let app = @web.App::new().get("/", _ => @web.Response::text("hello"))
  let app = app.get("/stream", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"hel")
      @web.BodySink::write(sink, b"lo")
    })
  })
  for path in ["/", "/stream"] {
    let req = TestRequest::new(@http.Get, path)
    assert_eq(req.send(app, max_response_bytes=5).body(), b"hello")
    let result = Ok(req.send(app, max_response_bytes=4)) catch {
      error => Err(error)
    }
    guard result is Err(TestError::ResponseTooLarge(4)) else {
      fail("capture should fail at the byte limit")
    }
  }
}

///|
async test "a truncated declared stream does not return a successful capture" {
  let app = @web.App::new().get("/", _ => {
    @web.Response::stream(
      async fn(sink) { @web.BodySink::write(sink, b"hi") },
      length=5L,
    )
  })
  let result = Ok(TestRequest::new(@http.Get, "/").send(app)) catch {
    error => Err(error)
  }
  guard result is Err(TestError::DeclaredLengthMismatch(5L, 2)) else {
    fail("declared stream length did not match captured bytes")
  }
}

///|
async test "a cooperative producer is cancelled at the request deadline" {
  let app = @web.App::new().get("/", _ => {
    @web.Response::stream(async fn(sink) {
      @async.sleep(200)
      @web.BodySink::write(sink, b"late")
    })
  })
  let result = Ok(TestRequest::new(@http.Get, "/").send(app, timeout_ms=10)) catch {
    error => Err(error)
  }
  guard result is Err(@async.TimeoutError) else {
    fail("the producer should exceed the test deadline")
  }
}

///|
async test "bodyless statuses never invoke a producer" {
  let calls = Ref(0)
  let req = TestRequest::new(@http.Get, "/")
  for code in [204, 205, 304] {
    let app = @web.App::new().get("/", _ => {
      @web.Response::stream(async fn(sink) {
        calls.val += 1
        @web.BodySink::write(sink, b"unexpected")
      }).status(code)
    })
    let response = req.send(app, max_response_bytes=0)
    assert_eq(response.status(), code)
    assert_eq(response.body(), b"")
  }
  assert_eq(calls.val, 0)
}

///|
async test "fixture misuse errors are distinct from app responses" {
  let req = TestRequest::new(@http.Get, "/")
  let upgraded = Ref(false)
  let app = @web.App::new().get("/", _ => {
    @web.Response::new(101).upgrade(fn(_sink, _read) { upgraded.val = true })
  })
  let invalid = Ok(req.send(app, timeout_ms=0)) catch { err => Err(err) }
  guard invalid is Err(TestError::InvalidLimits) else {
    fail("invalid deadline accepted")
  }
  let result = Ok(req.send(app)) catch { err => Err(err) }
  guard result is Err(TestError::UnsupportedUpgrade) else {
    fail("protocol upgrade captured in-process")
  }
  assert_false(upgraded.val)
}

///|
async test "a write after the producer ends is reported without a partial result" {
  let app = @web.App::new().get("/", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"first")
      @web.BodySink::end(sink)
      @web.BodySink::write(sink, b"second")
    })
  })
  let result = Ok(TestRequest::new(@http.Get, "/").send(app)) catch {
    err => Err(err)
  }
  guard result is Err(TestError::WriteAfterEnd) else {
    fail("write after end was accepted")
  }
}
