///|
/// Fixed bytes then EOF, with an optional transport peer address.
struct OutcomeFixed {
  prefix : Bytes
  mut pos : Int32
  output : @buffer.Buffer
  peer : String?
}

///|
fn OutcomeFixed::new(prefix : Bytes, peer~ : String? = None) -> OutcomeFixed {
  { prefix, pos: 0, output: @buffer.Buffer(), peer, }
}

///|
pub impl Transport for OutcomeFixed with fn peer_addr(self) {
  self.peer
}

///|
pub impl Transport for OutcomeFixed with fn read_some(self, max_len~) {
  let remaining = self.prefix.length() - self.pos
  if remaining <= 0 {
    return None
  }
  let take = if remaining < max_len { remaining } else { max_len }
  let out = self.prefix[self.pos:self.pos + take].to_owned()
  self.pos = self.pos + take
  Some(out)
}

///|
pub impl Transport for OutcomeFixed with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for OutcomeFixed with fn close(self) {
  ignore(self)
}

///|
/// One prefix, then silence: lets head and body deadlines fire.
struct OutcomeStall {
  prefix : Bytes
  mut sent : Bool
  output : @buffer.Buffer
}

///|
fn OutcomeStall::new(prefix : Bytes) -> OutcomeStall {
  { prefix, sent: false, output: @buffer.Buffer(), }
}

///|
pub impl Transport for OutcomeStall with fn peer_addr(_self) {
  Some("203.0.113.9:5555")
}

///|
pub impl Transport for OutcomeStall with fn read_some(self, max_len~) {
  if !self.sent {
    self.sent = true
    let take = if self.prefix.length() < max_len {
      self.prefix.length()
    } else {
      max_len
    }
    return Some(self.prefix[:take].to_owned())
  }
  @async.sleep(5_000)
  None
}

///|
pub impl Transport for OutcomeStall with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for OutcomeStall with fn close(self) {
  ignore(self)
}

///|
struct OutcomeH2 {
  input : Bytes
  mut sent : Bool
  output : @buffer.Buffer
}

///|
fn OutcomeH2::new(input : Bytes) -> OutcomeH2 {
  { input, sent: false, output: @buffer.Buffer(), }
}

///|
pub impl Transport for OutcomeH2 with fn peer_addr(_self) {
  Some("198.51.100.20:1234")
}

///|
pub impl Transport for OutcomeH2 with fn read_some(self, max_len~) {
  if self.sent {
    return None
  }
  self.sent = true
  let take = if self.input.length() < max_len {
    self.input.length()
  } else {
    max_len
  }
  Some(self.input[:take].to_owned())
}

///|
pub impl Transport for OutcomeH2 with fn write_all(self, data) {
  self.output.write_bytesview(data)
}

///|
pub impl Transport for OutcomeH2 with fn close(self) {
  ignore(self)
}

///|
fn outcome_observer(seen : Array[@web.RequestOutcome]) -> @web.RequestObserver {
  outcome => seen.push(outcome)
}

///|
fn outcome_app() -> @web.App {
  @web.App::new()
  .try_get("/ok", _ => @web.Response::text("ok"))
  .try_post("/only", _ => @web.Response::text("only"))
  .try_post("/echo", req => @web.Response::bytes(req.body()))
  .try_post("/limited", req => @web.Response::bytes(req.body()), body_limit=4L)
}

///|
async test "H1 observer reports 200, 404, 405, and OPTIONS exactly once" {
  let seen : Array[@web.RequestOutcome] = []
  let input = b"GET /ok HTTP/1.1\r\nHost: a\r\n\r\nGET /missing HTTP/1.1\r\nHost: a\r\n\r\nGET /only HTTP/1.1\r\nHost: a\r\n\r\nOPTIONS /ok HTTP/1.1\r\nHost: a\r\n\r\n"
  let t = OutcomeFixed::new(input, peer=Some("203.0.113.9:5555"))
  let transport : &Transport = t
  let conn = Connection::new(transport)
  let config = Config::new().request_observer(outcome_observer(seen))
  serve_connection(outcome_app(), conn, config) catch {
    _ => ()
  }
  assert_eq(seen.length(), 4)
  assert_eq(seen.map(o => o.status), [200, 404, 405, 204])
  assert_eq(seen.map(o => o.outcome.label()), [
    "completed", "completed", "completed", "completed",
  ])
  assert_eq(seen.map(o => o.verb), ["GET", "GET", "GET", "OPTIONS"])
  assert_eq(seen.map(o => o.path), ["/ok", "/missing", "/only", "/ok"])
  assert_eq(seen[0].route_pattern, Some("/ok"))
  assert_eq(seen[1].route_pattern, None)
  assert_eq(seen[0].peer, Some("203.0.113.9:5555"))
  for outcome in seen {
    assert_true(outcome.duration_ms >= 0L)
  }
}

///|
async test "H1 observer classifies early 400, 413, 417, and 431 responses" {
  let app = outcome_app()
  // 400 malformed head.
  let seen400 : Array[@web.RequestOutcome] = []
  let t400 = OutcomeFixed::new(b"BAD\r\n\r\n")
  let transport400 : &Transport = t400
  let conn400 = Connection::new(transport400)
  serve_connection(
    app,
    conn400,
    Config::new().request_observer(outcome_observer(seen400)),
  ) catch {
    _ => ()
  }
  assert_eq(seen400.length(), 1)
  assert_eq(seen400[0].status, 400)
  assert_eq(seen400[0].outcome.label(), "parse_error")
  assert_eq(seen400[0].verb, "")
  assert_eq(seen400[0].path, "")

  // 413 declared body cap.
  let seen413 : Array[@web.RequestOutcome] = []
  let t413 = OutcomeFixed::new(
    b"POST /limited HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n\r\nhello",
  )
  let transport413 : &Transport = t413
  let conn413 = Connection::new(transport413)
  serve_connection(
    app,
    conn413,
    Config::new().request_observer(outcome_observer(seen413)),
  ) catch {
    _ => ()
  }
  assert_eq(seen413.length(), 1)
  assert_eq(seen413[0].status, 413)
  assert_eq(seen413[0].outcome.label(), "body_too_large")
  assert_eq(seen413[0].verb, "POST")
  assert_eq(seen413[0].path, "/limited")
  assert_eq(seen413[0].route_pattern, Some("/limited"))

  // 417 unsupported Expect.
  let seen417 : Array[@web.RequestOutcome] = []
  let t417 = OutcomeFixed::new(
    b"POST /echo HTTP/1.1\r\nHost: a\r\nExpect: 202-accepted\r\n\r\n",
  )
  let transport417 : &Transport = t417
  let conn417 = Connection::new(transport417)
  serve_connection(
    app,
    conn417,
    Config::new().request_observer(outcome_observer(seen417)),
  ) catch {
    _ => ()
  }
  assert_eq(seen417.length(), 1)
  assert_eq(seen417[0].status, 417)
  assert_eq(seen417[0].outcome.label(), "expectation_failed")
  assert_eq(seen417[0].route_pattern, Some("/echo"))

  // 431 oversized head.
  let seen431 : Array[@web.RequestOutcome] = []
  let big = "GET /ok HTTP/1.1\r\nHost: a\r\nX-Big: " +
    "a".repeat(20_000) +
    "\r\n\r\n"
  let t431 = OutcomeFixed::new(@utf8.encode(big))
  let transport431 : &Transport = t431
  let conn431 = Connection::new(transport431)
  serve_connection(
    app,
    conn431,
    Config::new().request_observer(outcome_observer(seen431)),
  ) catch {
    _ => ()
  }
  assert_eq(seen431.length(), 1)
  assert_eq(seen431[0].status, 431)
  assert_eq(seen431[0].outcome.label(), "header_too_large")
}

///|
async test "H1 observer reports head and body timeouts with 408" {
  let app = outcome_app()
  let seen_head : Array[@web.RequestOutcome] = []
  let t_head = OutcomeStall::new(b"GET /ok HTTP/1.1\r\nHost: a\r\n")
  let transport_head : &Transport = t_head
  let conn_head = Connection::new(transport_head)
  serve_connection(
    app,
    conn_head,
    Config::new()
    .head_timeout_ms(20)
    .request_observer(outcome_observer(seen_head)),
  ) catch {
    _ => ()
  }
  assert_eq(seen_head.length(), 1)
  assert_eq(seen_head[0].status, 408)
  assert_eq(seen_head[0].outcome.label(), "head_timeout")
  assert_eq(seen_head[0].verb, "")
  assert_true(@utf8.decode_lossy(t_head.output.to_bytes()).contains("408"))

  let seen_body : Array[@web.RequestOutcome] = []
  let t_body = OutcomeStall::new(
    b"POST /echo HTTP/1.1\r\nHost: a\r\nContent-Length: 3\r\n\r\n",
  )
  let transport_body : &Transport = t_body
  let conn_body = Connection::new(transport_body)
  serve_connection(
    app,
    conn_body,
    Config::new()
    .body_timeout_ms(20)
    .request_observer(outcome_observer(seen_body)),
  ) catch {
    _ => ()
  }
  assert_eq(seen_body.length(), 1)
  assert_eq(seen_body[0].status, 408)
  assert_eq(seen_body[0].outcome.label(), "body_timeout")
  assert_eq(seen_body[0].verb, "POST")
  assert_eq(seen_body[0].path, "/echo")
  assert_eq(seen_body[0].route_pattern, Some("/echo"))
}

///|
async test "observer waits for streaming and upgrade responses" {
  let producer_ran = [false]
  let app = @web.App::new()
    .try_get("/stream", _ => {
      @web.Response::stream(
        async fn(sink) {
          @async.sleep(10)
          producer_ran[0] = true
          @web.BodySink::write(sink, b"done")
        },
        length=4L,
      )
    })
    .try_get("/upgrade", _ => {
      @web.Response::text("").upgrade(async fn(sink, _read) {
        @web.BodySink::write(sink, b"x")
      })
    })
  let seen : Array[@web.RequestOutcome] = []
  let stream_t = OutcomeFixed::new(b"GET /stream HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport_stream : &Transport = stream_t
  let conn = Connection::new(transport_stream)
  serve_connection(
    app,
    conn,
    Config::new().request_observer(outcome_observer(seen)),
  ) catch {
    _ => ()
  }
  assert_eq(producer_ran[0], true)
  assert_eq(seen.length(), 1)
  assert_eq(seen[0].status, 200)
  assert_eq(seen[0].path, "/stream")

  let seen_upgrade : Array[@web.RequestOutcome] = []
  let upgrade_t = OutcomeFixed::new(b"GET /upgrade HTTP/1.1\r\nHost: a\r\n\r\n")
  let transport_upgrade : &Transport = upgrade_t
  let conn_upgrade = Connection::new(transport_upgrade)
  serve_connection(
    app,
    conn_upgrade,
    Config::new().request_observer(outcome_observer(seen_upgrade)),
  ) catch {
    _ => ()
  }
  assert_eq(seen_upgrade.length(), 1)
  assert_eq(seen_upgrade[0].path, "/upgrade")
}

///|
async test "observer errors are swallowed and paths are bounded" {
  let app = outcome_app()
  let input = b"GET /ok HTTP/1.1\r\nHost: a\r\n\r\n"
  let t = OutcomeFixed::new(input)
  let transport : &Transport = t
  let conn = Connection::new(transport)
  let config = Config::new().request_observer(_outcome => {
    raise Failure("observer failed")
  })
  serve_connection(app, conn, config) catch {
    _ => ()
  }
  let out = @utf8.decode_lossy(t.output.to_bytes())
  assert_true(out.contains("200 OK"), msg=out)
  assert_true(out.contains("ok"), msg=out)

  let seen : Array[@web.RequestOutcome] = []
  let long_path = "/" + "a".repeat(300)
  let long_input = "GET " + long_path + " HTTP/1.1\r\nHost: a\r\n\r\n"
  let long_t = OutcomeFixed::new(@utf8.encode(long_input))
  let transport_long : &Transport = long_t
  let conn_long = Connection::new(transport_long)
  serve_connection(
    outcome_app(),
    conn_long,
    Config::new().request_observer(outcome_observer(seen)),
  ) catch {
    _ => ()
  }
  assert_eq(seen.length(), 1)
  assert_eq(seen[0].path.length(), 256)
}

///|
fn outcome_h2_request(verb : String, path : String, body : Bytes?) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(@http2.client_preface())
  @http2.encode_frame(
    out,
    @http2.FrameType::Settings,
    0,
    0,
    @http2.encode_settings([]),
  )
  let fields = [
    @http2.Field::{ name: ":method", value: verb, },
    @http2.Field::{ name: ":scheme", value: "http", },
    @http2.Field::{ name: ":path", value: path, },
    @http2.Field::{ name: ":authority", value: "a", },
  ]
  match body {
    Some(data) => {
      fields.push(@http2.Field::{
        name: "content-length",
        value: data.length().to_string(),
      })
      @http2.encode_frame(
        out,
        @http2.FrameType::Headers,
        @http2.flag_end_headers(),
        1,
        @http2.encode_fields(fields),
      )
      @http2.encode_frame(
        out,
        @http2.FrameType::Data,
        @http2.flag_end_stream(),
        1,
        data,
      )
    }
    None =>
      @http2.encode_frame(
        out,
        @http2.FrameType::Headers,
        @http2.flag_end_headers() | @http2.flag_end_stream(),
        1,
        @http2.encode_fields(fields),
      )
  }
  out.to_bytes()
}

///|
async test "H2 observer reports normal and early rejected streams once" {
  let app = outcome_app()
  let seen : Array[@web.RequestOutcome] = []
  let t = OutcomeH2::new(outcome_h2_request("GET", "/ok", None))
  let conn_t : &Transport = t
  ignore(
    @async.with_timeout(2_000, async fn() {
      serve_h2_with_prefix(
        app,
        conn_t,
        b"",
        idle_timeout_ms=200,
        request_observer=outcome_observer(seen),
      ) catch {
        _ => ()
      }
    }) catch {
      _ => ()
    },
  )
  assert_eq(seen.length(), 1)
  assert_eq(seen[0].status, 200)
  assert_eq(seen[0].outcome.label(), "completed")
  assert_eq(seen[0].verb, "GET")
  assert_eq(seen[0].path, "/ok")
  assert_eq(seen[0].route_pattern, Some("/ok"))
  assert_eq(seen[0].peer, Some("198.51.100.20:1234"))

  let rejected : Array[@web.RequestOutcome] = []
  let t2 = OutcomeH2::new(
    outcome_h2_request("POST", "/limited", Some(b"hello")),
  )
  let conn_t2 : &Transport = t2
  ignore(
    @async.with_timeout(2_000, async fn() {
      serve_h2_with_prefix(
        app,
        conn_t2,
        b"",
        idle_timeout_ms=200,
        request_observer=outcome_observer(rejected),
      ) catch {
        _ => ()
      }
    }) catch {
      _ => ()
    },
  )
  assert_eq(rejected.length(), 1)
  assert_eq(rejected[0].status, 413)
  assert_eq(rejected[0].outcome.label(), "body_too_large")
  assert_eq(rejected[0].path, "/limited")
  assert_eq(rejected[0].route_pattern, Some("/limited"))
}
