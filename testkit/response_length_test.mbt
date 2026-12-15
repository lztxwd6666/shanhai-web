///|
fn report_length_layer() -> @web.Layer {
  @web.Layer::new("report-length", async fn(req, next) {
    let response = next.call(req)
    let length = match response.content_length() {
      Some(bytes) => bytes.to_string()
      None => "unknown"
    }
    response.header("X-Report-Bytes", length)
  })
}

///|
async test "middleware sees the declared report length without running a HEAD producer" {
  let calls = Ref(0)
  let app = @web.App::new()
    .get("/report", _ => {
      @web.Response::stream(
        async fn(sink) {
          calls.val += 1
          @web.BodySink::write(sink, b"red\nblue\n")
        },
        length=9L,
      )
    })
    .wrap(report_length_layer())
  let head = @testkit.TestRequest::new(@http.Head, "/report").send(app)
  assert_eq(head.status(), 200)
  assert_eq(head.body(), b"")
  assert_eq(calls.val, 0)
  assert_eq(head.header("x-report-bytes"), Some("9"))
  let get = @testkit.TestRequest::new(@http.Get, "/report").send(app)
  assert_eq(get.body(), b"red\nblue\n")
  assert_eq(get.header("x-report-bytes"), Some("9"))
  assert_eq(calls.val, 1)
}

///|
async test "middleware distinguishes an unsized report from a buffered body" {
  let app = @web.App::new()
    .get("/updates", _ => {
      @web.Response::stream(async fn(sink) {
        @web.BodySink::write(sink, b"ready\n")
      }).status(202)
    })
    .get("/summary", _ => @web.Response::text("all good"))
    .wrap(report_length_layer())
  let streamed = @testkit.TestRequest::new(@http.Get, "/updates").send(app)
  assert_eq(streamed.status(), 202)
  assert_eq(streamed.body(), b"ready\n")
  assert_eq(streamed.header("x-report-bytes"), Some("unknown"))
  let buffered = @testkit.TestRequest::new(@http.Get, "/summary").send(app)
  assert_eq(buffered.body(), b"all good")
  assert_eq(buffered.header("x-report-bytes"), Some("8"))
}
