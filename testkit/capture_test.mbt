///|
async test "a producer cannot hide incomplete capture by handling a sink error" {
  let app = @web.App::new().get("/summary", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"first row\n")
      // A producer may gracefully handle an unwritable sink and clean up.
      @web.BodySink::write(sink, b"second row\n") catch {
        _ => ()
      }
      @web.BodySink::end(sink)
    })
  })
  let request = @testkit.TestRequest::new(@http.Get, "/summary")
  assert_eq(
    request.send(app, max_response_bytes=21).body(),
    b"first row\nsecond row\n",
  )
  let result = Ok(request.send(app, max_response_bytes=10)) catch {
    error => Err(error)
  }
  match result {
    Err(@testkit.TestError::ResponseTooLarge(10)) => ()
    Err(error) => fail("unexpected capture error: " + error.to_string())
    Ok(response) =>
      fail(
        "incomplete capture returned: " + @utf8.decode_lossy(response.body()),
      )
  }
}

///|
async test "a handled write after end is still a capture error" {
  let app = @web.App::new().get("/summary", _ => {
    @web.Response::stream(async fn(sink) {
      @web.BodySink::write(sink, b"first row\n")
      @web.BodySink::end(sink)
      @web.BodySink::write(sink, b"second row\n") catch {
        _ => ()
      }
    })
  })
  let result = Ok(@testkit.TestRequest::new(@http.Get, "/summary").send(app)) catch {
    error => Err(error)
  }
  guard result is Err(@testkit.TestError::WriteAfterEnd) else {
    fail("handled write after end was accepted")
  }
}
