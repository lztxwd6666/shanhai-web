///|
async test "producer cleanup cannot turn a test deadline into a partial response" {
  let cleaned = Ref(false)
  let app = @web.App::new().get("/report", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"first row\n")
      match @async.handle_cancellation(() => @async.sleep(200)) {
        None => cleaned.val = true
        Some(_) => @web.BodySink::write(sink, b"second row\n")
      }
    })
  })
  let result = Ok(
    @testkit.TestRequest::new(@http.Get, "/report").send(app, timeout_ms=10),
  ) catch {
    error => Err(error)
  }
  assert_true(cleaned.val, msg="the producer must finish cleanup")
  guard result is Err(@async.TimeoutError) else {
    fail("the deadline must not return the report prefix as success")
  }
}

///|
async test "a handler returning after deadline cleanup does not start its producer" {
  let cleaned = Ref(false)
  let ran_producer = Ref(false)
  let app = @web.App::new().get("/report", _ => {
    if @async.handle_cancellation(() => @async.sleep(200)) is None {
      cleaned.val = true
    }
    @web.Response::stream(async fn(sink) {
      ran_producer.val = true
      @web.BodySink::write(sink, b"report\n")
    })
  })
  let result = Ok(
    @testkit.TestRequest::new(@http.Get, "/report").send(app, timeout_ms=10),
  ) catch {
    error => Err(error)
  }
  assert_true(cleaned.val, msg="the handler must finish cleanup")
  assert_false(ran_producer.val)
  guard result is Err(@async.TimeoutError) else {
    fail("the handler returned a response after the test deadline")
  }
}
