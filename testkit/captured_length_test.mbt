///|
async test "captured HEAD responses retain representation length without wire headers" {
  let calls = Ref(0)
  let app = @web.App::new()
    .try_get("/report", _ => {
      @web.Response::stream(
        async fn(sink) {
          calls.val += 1
          @web.BodySink::write(sink, b"report")
        },
        length=6L,
      )
    })
    .try_get("/updates", _ => @web.Response::stream(_ => ()))
    .try_get("/summary", _ => @web.Response::text("ready"))
  for
    (target, expected) in [
      ("/report", Some(6L)),
      ("/updates", None),
      ("/summary", Some(5L)),
    ] {
    let response = @testkit.TestRequest::new(@http.Head, target).send(app)
    assert_eq(response.content_length(), expected)
    assert_eq(response.body(), b"")
    assert_eq(response.header("Content-Length"), None)
  }
  assert_eq(calls.val, 0)
}
