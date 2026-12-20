///|
fn with_events(app : @web.App) -> @web.App {
  app.try_get("/events", req => {
    let first = match @sse.last_event_id(req) {
      Some("1") => 1
      Some("2") => 2
      _ => 0
    }
    let end = if req.query_string() == Some("batch=first") { 1 } else { 2 }
    @sse.response(
      async fn(stream) {
        let events = [
          @sse.Event::new(data="café\ntea", id="1", kind="update"),
          @sse.Event::new(data="maps", id="2"),
        ]
        for i in first..<end {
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
fn with_finite_timeline(app : @web.App) -> @web.App {
  app
  .try_get("/timeline", _ => {
    @sse.response(
      async fn(stream) {
        if stream.try_send(@sse.Event::new(data="ready")) is @sse.Disconnected {
          return
        }
        ignore(stream.try_send(@sse.Event::ping(comment="complete")))
      },
      heartbeat_interval_ms=0,
    )
  })
  .try_get("/ready", _ => @web.Response::text("ready"))
}

///|
let verifier : String =
  #|import http.client
  #|import sys
  #|
  #|def read_events(headers, piece_size=128):
  #|    conn = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|    try:
  #|        conn.request("GET", "/events", headers=headers)
  #|        response = conn.getresponse()
  #|        assert (response.version, response.status) == (11, 200)
  #|        assert response.chunked
  #|        assert response.getheader("Content-Type") == "text/event-stream"
  #|        assert response.getheader("Cache-Control") == "no-cache"
  #|        assert response.getheader("X-Accel-Buffering") == "no"
  #|        body = bytearray()
  #|        while len(body) < 128:
  #|            piece = response.read(min(piece_size, 128 - len(body)))
  #|            if not piece:
  #|                return bytes(body)
  #|            body.extend(piece)
  #|        raise AssertionError("fixture exceeded its 127-byte budget")
  #|    finally:
  #|        conn.close()
  #|
  #|first = read_events({})
  #|assert first == "id: 1\nevent: update\ndata: café\ndata: tea\n\nid: 2\ndata: maps\n\n".encode("utf-8"), first
  #|assert read_events({}, piece_size=3) == first
  #|checkpoint = first.splitlines()[0].removeprefix(b"id: ").decode("ascii")
  #|suffix = read_events({"Last-Event-ID": checkpoint})
  #|assert suffix == b"id: 2\ndata: maps\n\n", suffix
  #|print("verified SSE delivery with two body read sizes and resume over three HTTP/1.1 connections")
  #|
  #|conn = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|try:
  #|    conn.request("GET", "/timeline")
  #|    stream = conn.getresponse()
  #|    sock = conn.sock
  #|    assert sock is not None
  #|    assert (stream.status, stream.chunked) == (200, True)
  #|    assert stream.read(64) == b"data: ready\n\n: complete\n\n"
  #|    assert stream.isclosed()
  #|    conn.request("GET", "/ready")
  #|    assert conn.sock is sock, "client silently opened a different connection"
  #|    ready = conn.getresponse()
  #|    assert (ready.status, ready.read(16)) == (200, b"ready")
  #|finally:
  #|    conn.close()
  #|print("verified finite SSE completion and a second request on the same HTTP/1.1 connection")

///|
let paced_timeline : String =
  #|import http.client
  #|import statistics
  #|import sys
  #|import time
  #|
  #|first_event = b"data: ready\n\n"
  #|
  #|def sample(conn, expected_socket):
  #|    start = time.perf_counter_ns()
  #|    conn.request("GET", "/timeline", headers={"Accept": "text/event-stream"})
  #|    with conn.getresponse() as response:
  #|        assert conn.sock is expected_socket
  #|        assert (response.version, response.status, response.chunked) == (11, 200, True)
  #|        assert response.getheader("Content-Type") == "text/event-stream"
  #|        assert response.getheader("Cache-Control") == "no-cache"
  #|        assert response.read(len(first_event)) == first_event
  #|        first = time.perf_counter_ns()
  #|        assert response.read(64) == b": complete\n\n"
  #|        end = time.perf_counter_ns()
  #|        assert response.isclosed() and conn.sock is expected_socket
  #|    return start, (first - start) / 1e6, (end - start) / 1e6
  #|
  #|conn = http.client.HTTPConnection(sys.argv[1], timeout=2)
  #|try:
  #|    conn.connect()
  #|    sock = conn.sock
  #|    assert sock is not None
  #|    start, _, _ = sample(conn, sock)
  #|    observations = []
  #|    for _ in range(12):
  #|        previous = start
  #|        remaining = (previous + 50_000_000 - time.perf_counter_ns()) / 1e9
  #|        if remaining > 0:
  #|            time.sleep(remaining)
  #|        start, first_ms, end_ms = sample(conn, sock)
  #|        assert start - previous >= 50_000_000
  #|        observations.append((first_ms, end_ms))
  #|    for label, values in zip(("first complete event", "complete HTTP body"), zip(*observations)):
  #|        print(f"{label}: n={len(values)}, median={statistics.median(values):.3f} ms, max={max(values):.3f} ms")
  #|finally:
  #|    conn.close()

///|
async fn verify_buffered_resume(address : String) -> Unit {
  let client = @client.Client::new().max_body_bytes(127).timeout_ms(2000)
  defer client.close()
  let url = "http://\{address}/events"
  let first = client.send(
    @client.Request::new(verb="GET", url=url + "?batch=first"),
  )
  let (initial, checkpoint) = read_batch(first)
  assert_eq(initial, [("update", "café\ntea", "1")])
  guard checkpoint is Some("1" as id) else {
    fail("first batch has no checkpoint")
  }
  let resumed = client.send(
    @client.Request::new(verb="GET", url~).header("Last-Event-ID", id),
  )
  let (suffix, cursor) = read_batch(resumed)
  assert_eq(suffix, [("message", "maps", "2")])
  assert_eq(cursor, Some("2"))
  println("verified buffered SSE resume from an observed EOF cursor")
}

///|
async fn read_batch(
  response : @client.Response,
) -> (Array[(String, String, String)], String?) {
  assert_eq(response.status, 200)
  assert_eq(response.header("Content-Type"), Some("text/event-stream"))
  let events = []
  let mut offset = 0
  let (end, cursor) = @sse.consume_client_events_with_cursor(
    max_bytes=128,
    read=fn(limit) {
      if offset == response.body.length() {
        return None
      }
      let remaining = response.body.length() - offset
      let stop = offset + (if limit < remaining { limit } else { remaining })
      let chunk = response.body[offset:stop].to_owned()
      offset = stop
      Some(chunk)
    },
    on_event=fn(event) {
      events.push((event.kind, event.data, event.id))
      true
    },
  )
  assert_true(end is EndOfInput)
  (events, cursor)
}

///|
async fn main {
  let paced = match @env.args() {
    [_] => false
    [_, "--paced-timeline"] => true
    _ => fail("expected no arguments or --paced-timeline")
  }
  let app = with_finite_timeline(with_events(@web.App::new()))
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, @server.Config::new()),
        no_wait=true,
      )
      if !paced {
        verify_buffered_resume(address)
      }
      let script = if paced { paced_timeline } else { verifier }
      let status = @process.run(
        "python3",
        ["-I", "-B", "-c", script, address],
        cancel_handler=@process.hard_cancel(),
      )
      assert_eq(status.exit_code, 0)
    })
  })
}
