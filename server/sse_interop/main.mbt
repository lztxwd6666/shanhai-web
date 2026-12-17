///|
fn with_events(app : @web.App) -> @web.App {
  app.try_get("/events", req => {
    let first = match @sse.last_event_id(req) {
      Some("1") => 1
      Some("2") => 2
      _ => 0
    }
    @sse.response(
      async fn(stream) {
        let events = [
          @sse.Event::new(data="one", id="1"),
          @sse.Event::new(data="two", id="2"),
        ]
        for i in first..<events.length() {
          if stream.try_send(events[i]) is @sse.Disconnected {
            return
          }
        }
      },
      heartbeat_interval_ms=0,
    )
  })
}

///|
let verifier : String =
  #|import http.client
  #|import sys
  #|
  #|def read_events(headers):
  #|    conn = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|    try:
  #|        conn.request("GET", "/events", headers=headers)
  #|        response = conn.getresponse()
  #|        assert (response.version, response.status) == (11, 200)
  #|        assert response.chunked
  #|        assert response.getheader("Content-Type") == "text/event-stream"
  #|        assert response.getheader("Cache-Control") == "no-cache"
  #|        assert response.getheader("X-Accel-Buffering") == "no"
  #|        return response.read(128)
  #|    finally:
  #|        conn.close()
  #|
  #|first = read_events({})
  #|assert first == b"id: 1\ndata: one\n\nid: 2\ndata: two\n\n", first
  #|checkpoint = first.splitlines()[0].removeprefix(b"id: ").decode("ascii")
  #|suffix = read_events({"Last-Event-ID": checkpoint})
  #|assert suffix == b"id: 2\ndata: two\n\n", suffix
  #|print("verified SSE replay over two independent HTTP/1.1 connections")

///|
async fn main {
  let app = with_events(@web.App::new())
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      ignore(
        @process.run(
          "python3",
          ["-I", "-B", "-c", verifier, address],
          cancel_handler=@process.hard_cancel(),
        ),
      )
    })
  })
}
