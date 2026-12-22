///|
fn with_events(app : @web.App) -> @web.App {
  app.try_get("/events", req => {
    let first = match @sse.last_event_id(req) {
      Some("1") => 1
      Some("2") => 2
      _ => 0
    }
    let automatic = req.query_string() == Some("batch=automatic")
    if automatic && first == 2 {
      return @web.Response::new(204)
    }
    let end = if automatic {
      first + 1
    } else if req.query_string() == Some("batch=first") {
      1
    } else {
      2
    }
    @sse.response(
      async fn(stream) {
        let events = [
          @sse.Event::new(
            data="café\ntea",
            id="1",
            kind="update",
            retry?=if automatic { Some(25) } else { None },
          ),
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
let h2_resume : String =
  #|const assert = require("node:assert/strict");
  #|const http2 = require("node:http2");
  #|const { once } = require("node:events");
  #|const address = process.argv[1];
  #|assert.match(address, /^127\.0\.0\.1:[0-9]+$/);
  #|async function main() {
  #|  const session = http2.connect("http://" + address);
  #|  try {
  #|    await once(session, "connect");
  #|    const socket = session.socket;
  #|    async function fetch(path, id, cursor) {
  #|      assert.equal(session.socket, socket);
  #|      const headers = { ":method": "GET", ":path": path };
  #|      if (cursor !== undefined) headers["last-event-id"] = cursor;
  #|      const stream = session.request(headers);
  #|      const response = once(stream, "response");
  #|      const chunks = [];
  #|      let size = 0;
  #|      for await (const chunk of stream) {
  #|        size += chunk.length;
  #|        assert.ok(size <= 127);
  #|        chunks.push(chunk);
  #|      }
  #|      const [head] = await response;
  #|      assert.equal(stream.id, id);
  #|      assert.equal(stream.rstCode, 0);
  #|      assert.equal(head[":status"], 200);
  #|      assert.equal(head["transfer-encoding"], undefined);
  #|      assert.equal(session.socket, socket);
  #|      if (path.startsWith("/events")) {
  #|        assert.equal(head["content-type"], "text/event-stream");
  #|      }
  #|      return Buffer.concat(chunks);
  #|    }
  #|    const first = await fetch("/events?batch=first", 1);
  #|    assert.deepEqual(first, Buffer.from("id: 1\nevent: update\ndata: café\ndata: tea\n\n"));
  #|    const cursor = first.toString("utf8").split("\n")[0].slice(4);
  #|    assert.deepEqual(await fetch("/events", 3, cursor), Buffer.from("id: 2\ndata: maps\n\n"));
  #|    assert.deepEqual(await fetch("/ready", 5), Buffer.from("ready"));
  #|    console.log("verified SSE resume cursor and clean HTTP/2 completion across streams 1, 3 and 5");
  #|  } finally { session.destroy(); }
  #|}
  #|main().catch(error => { console.error(error); process.exitCode = 1; });

///|
let automatic_resume : String =
  #|const assert = require("node:assert/strict");
  #|const address = process.argv[1];
  #|assert.match(address, /^127[.]0[.]0[.]1:[0-9]+$/);
  #|const source = new EventSource("http://" + address + "/events?batch=automatic");
  #|const events = [];
  #|// Node's reconnect timer is unreferenced; own a bounded lifetime for the check.
  #|const watchdog = setTimeout(() => {
  #|  source.close();
  #|  throw new Error("EventSource did not reach terminal closure");
  #|}, 4000);
  #|source.addEventListener("update", event => events.push([event.type, event.data, event.lastEventId]));
  #|source.addEventListener("message", event => events.push([event.type, event.data, event.lastEventId]));
  #|source.addEventListener("error", () => {
  #|  // An ordinary EOF reconnects; the backend's 204 stops the client.
  #|  if (source.readyState !== EventSource.CLOSED) return;
  #|  clearTimeout(watchdog);
  #|  assert.deepEqual(events, [
  #|    ["update", "café\ntea", "1"],
  #|    ["message", "maps", "2"],
  #|  ]);
  #|  console.log("verified EventSource automatic cursor replay and terminal closure");
  #|});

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
  let mode = match @env.args() {
    [_] => "http1"
    [_, "--paced-timeline"] => "paced"
    [_, "--h2-resume"] => "http2"
    [_, "--eventsource-resume"] => "eventsource"
    _ =>
      fail(
        "expected no arguments, --paced-timeline, --h2-resume or --eventsource-resume",
      )
  }
  let app = with_finite_timeline(with_events(@web.App::new()))
  let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer listener.close()
  let address = listener.local_addr().to_string()
  let outcomes : Array[(String, String, Int32, String)] = []
  let config = if mode == "eventsource" {
    @server.Config::new().request_observer(outcome => {
      outcomes.push(
        (outcome.verb, outcome.path, outcome.status, outcome.outcome.label()),
      )
    })
  } else {
    @server.Config::new()
  }
  @async.with_timeout(6000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(
        () => @server.serve_forever(app, listener, config),
        no_wait=true,
      )
      if mode == "http1" {
        verify_buffered_resume(address)
      }
      let status = if mode == "http2" {
        @process.run(
          "node",
          ["-e", h2_resume, address],
          cancel_handler=@process.hard_cancel(),
        )
      } else if mode == "eventsource" {
        @process.run(
          "node",
          [
            "--no-use-env-proxy", "--experimental-eventsource", "-e", automatic_resume,
            address,
          ],
          cancel_handler=@process.hard_cancel(),
        )
      } else {
        let script = if mode == "paced" { paced_timeline } else { verifier }
        @process.run(
          "python3",
          ["-I", "-B", "-c", script, address],
          cancel_handler=@process.hard_cancel(),
        )
      }
      assert_eq(status.exit_code, 0)
      if mode == "eventsource" {
        assert_eq(outcomes, [
          ("GET", "/events", 200, "completed"),
          ("GET", "/events", 200, "completed"),
          ("GET", "/events", 204, "completed"),
        ])
        println(
          "verified two EventSource deliveries followed by one completed HTTP 204",
        )
      }
    })
  })
}
