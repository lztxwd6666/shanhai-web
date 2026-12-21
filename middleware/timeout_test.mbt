///|
fn timeout_request(target : String) -> @web.Request {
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
async test "timeout rejects invalid durations and statuses" {
  assert_true(timeout(0) is None)
  assert_true(timeout(-1) is None)
  assert_true(timeout(10, status=200) is None)
  assert_true(timeout(10, status=700) is None)
  assert_true(timeout(1) is Some(_))
  assert_true(timeout(10, status=503) is Some(_))
}

///|
async test "a slow handler returns the timeout status and observes cancellation" {
  let cancelled = [false]
  let layer = match timeout(20) {
    Some(layer) => layer
    None => fail("timeout config")
  }
  let app = @web.App::new()
    .wrap(layer)
    .get("/slow", _ => {
      match @async.handle_cancellation(async fn() { @async.sleep(200) }) {
        None => cancelled[0] = true
        Some(_) => ()
      }
      @web.Response::text("late")
    }) catch {
      _ => fail("route")
    }
  let started = @async.now()
  let response = app.handle(timeout_request("/slow"))
  let elapsed = @async.now() - started
  assert_eq(response.inner().status().code, 504)
  assert_eq(response.inner().body().bytes_of(), b"request timed out")
  assert_true(elapsed < 1_000L)
  assert_true(cancelled[0])
}

///|
async test "a fast handler passes through unchanged and custom status is used" {
  let layer = match timeout(100, status=503) {
    Some(layer) => layer
    None => fail("timeout config")
  }
  let app = @web.App::new()
    .wrap(layer)
    .try_get("/ok", _ => @web.Response::text("ok"))
    .try_get("/slow", _ => {
      @async.sleep(200)
      @web.Response::text("late")
    })
  let ok = app.handle(timeout_request("/ok"))
  assert_eq(ok.inner().status().code, 200)
  assert_eq(ok.inner().body().bytes_of(), b"ok")
  let slow = app.handle(timeout_request("/slow"))
  assert_eq(slow.inner().status().code, 503)
  assert_eq(slow.inner().body().bytes_of(), b"request timed out")
}

///|
async test "timeout does not cover a streaming producer after the handler returns" {
  let layer = match timeout(20) {
    Some(layer) => layer
    None => fail("timeout config")
  }
  let app = @web.App::new()
    .wrap(layer)
    .try_get("/stream", _ => {
      @web.Response::stream(
        async fn(sink) {
          @async.sleep(60)
          @web.BodySink::write(sink, b"done")
        },
        length=4L,
      )
    })
  let response = app.handle(timeout_request("/stream"))
  assert_eq(response.inner().status().code, 200)
  // The producer still runs to completion because the deadline covered only
  // the handler's return of the stream response.
  let sink = @web.BufferSink::new()
  match response.take_stream() {
    Some(produce) => produce(sink)
    None => fail("no producer")
  }
  assert_eq(sink.bytes(), b"done")
}
