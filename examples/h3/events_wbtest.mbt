///|
fn resumed_events_request(id : String) -> @web.Request {
  let headers = @http.Headers::new()
  headers.add("Last-Event-ID", id)
  @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/events",
      version=@http.Http11,
      headers~,
      body=b"",
    ),
    [],
  )
}

///|
async test "completed finite event stream asks the browser not to reconnect" {
  let app = with_demo_events(@web.App::new())
  let response = app.handle(resumed_events_request("2"))
  assert_eq(response.inner().status().code, 204)
  assert_false(response.is_streaming())
  assert_eq(response.inner().wire_body(@http.Get), b"")
}

///|
async test "finite event stream still replays the event after cursor one" {
  let app = with_demo_events(@web.App::new())
  let response = app.handle(resumed_events_request("1"))
  assert_eq(response.inner().status().code, 200)
  assert_eq(
    response.inner().headers().get("content-type"),
    Some("text/event-stream"),
  )
  guard response.take_stream() is Some(produce) else {
    fail("expected event stream")
  }
  let sink = @web.BufferSink::new()
  produce(sink)
  assert_eq(sink.bytes(), b"id: 2\ndata: done\n\n")
  assert_true(sink.is_ended())
}
