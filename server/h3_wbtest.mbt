///|
/// The HTTP/3 mapping is package-private and needs no libquiche, so it is
/// pinned here rather than in an end-to-end test.

///|
test "HTTP/3 :authority wins over a conflicting Host" {
  let request = match
    to_web_request(
      [
        (":method", "GET"),
        (":scheme", "http"),
        (":path", "/"),
        (":authority", "victim.example"),
        ("host", "attacker.example"),
      ],
      b"",
    ) {
    Some(r) => r
    None => fail("no request")
  }
  assert_eq(request.header("host"), Some("victim.example"))
}

///|
test "HTTP/3 without an authority keeps the Host field" {
  let request = match
    to_web_request(
      [
        (":method", "GET"),
        (":scheme", "http"),
        (":path", "/"),
        ("host", "attacker.example"),
      ],
      b"",
    ) {
    Some(r) => r
    None => fail("no request")
  }
  assert_eq(request.header("host"), Some("attacker.example"))
}

///|
test "QUIC v1 long header reads the actual CID lengths, never a partial ID" {
  let prefix = b"\xc0\x00\x00\x00\x01\x08dest-cid\x06source"
  for n in 0..<prefix.length() {
    assert_eq(parse_cids(prefix[:n].to_owned()), None)
  }
  assert_eq(parse_cids(prefix), Some((b"source", b"dest-cid")))
}

///|
test "HTTP/3 joins split Cookie lines before application dispatch" {
  guard to_web_request(
      [
        (":method", "GET"),
        (":scheme", "https"),
        (":authority", "localhost"),
        (":path", "/"),
        ("cookie", "lang=zh"),
        ("accept", "text/plain"),
        ("cookie", "theme=dark"),
      ],
      b"",
    )
    is Some(req) else {
    fail("missing HTTP/3 request")
  }
  assert_eq(req.inner().headers().get_all("cookie"), ["lang=zh; theme=dark"])
  assert_eq(req.cookie("theme"), Some("dark"))
}

///|
test "HTTP/3 response uses one representation length and no hop-specific fields" {
  let response = @web.Response::text("海")
    .header("Connection", "keep-alive")
    .header("TE", "trailers")
    .header("Transfer-Encoding", "chunked")
    .header("Date", "Sun, 06 Nov 1994 08:49:37 GMT")
    .set_cookie("lang=zh")
    .set_cookie("theme=dark")
  let (head, _) = h3_response_head(response)
  assert_eq(head, [
    (":status", "200"),
    ("content-type", "text/plain; charset=utf-8"),
    ("date", "Sun, 06 Nov 1994 08:49:37 GMT"),
    ("set-cookie", "lang=zh"),
    ("set-cookie", "theme=dark"),
    ("content-length", "3"),
  ])
}

///|
struct H3CountingGuard {
  calls : @ref.Ref[Int32]
}

///|
pub impl @web.Guard for H3CountingGuard with fn check(self, _req) {
  self.calls.val = self.calls.val + 1
  true
}

///|
async test "HTTP/3 resolves each guard once and keeps its cap across chunks" {
  let calls = @ref.Ref(0)
  let app = @web.App::new().try_post(
    "/echo/{id}",
    req => {
      guard req.param("id") == Some("7") else { return @web.Response::new(404) }
      @web.Response::bytes(req.body())
    },
    guards=[H3CountingGuard::{ calls, }],
    body_limit=3L,
  )
  let headers = [
    (":method", "POST"),
    (":scheme", "https"),
    (":path", "/echo/7"),
  ]
  let pending = PendingRequest::new(_ => app, headers)
  pending.append(b"ab")
  pending.append(b"c")
  let (verb, response) = pending.dispatch()
  assert_eq(response.inner().wire_body(verb), b"abc")
  assert_eq(calls.val, 1)
  let over = PendingRequest::new(_ => app, headers)
  over.append(b"abc")
  over.append(b"d")
  over.append(b"e")
  assert_eq(over.body.length(), 3)
  assert_eq(over.dispatch().1.inner().status().code, 413)
  assert_eq(calls.val, 2)
}

///|
async test "HTTP/3 distinguishes unsupported incremental requests from streamed responses" {
  let app = @web.App::new()
    .try_post("/upload", _ => @web.Response::new(200), streaming=true)
    .try_get("/events", _ => @web.Response::stream(_sink => ()))
  let upload = PendingRequest::new(_ => app, [
    (":method", "POST"),
    (":scheme", "https"),
    (":path", "/upload"),
  ])
  assert_eq(upload.dispatch().1.inner().status().code, 501)
  let events = PendingRequest::new(_ => app, [
    (":method", "GET"),
    (":scheme", "https"),
    (":path", "/events"),
  ])
  let response = events.dispatch().1
  assert_true(response.is_streaming())
  let head = h3_response_head(response).0
  assert_true(head.any(h => h.0 == "date"))
  assert_false(head.any(h => h.0 == "content-length"))
  assert_eq(
    PendingRequest::new(_ => app, []).dispatch().1.inner().status().code,
    400,
  )
}

///|
test "HTTP/3 streams describe their representation, not a stale header" {
  let stream = @web.Response::stream(_sink => (), length=42L).header(
    "Content-Length", "10",
  )
  let fields = h3_response_head(stream).0.filter(h => h.0 == "content-length")
  assert_eq(fields, [("content-length", "42")])
  let empty = h3_response_head(stream.status(204)).0
  assert_false(empty.any(h => h.0 == "content-length"))
}

///|
async test "HTTP/3 outcome metadata maps normal, invalid, and overflow requests" {
  let app = @web.App::new()
    .try_get("/", _ => @web.Response::text("ok"))
    .try_post("/echo", req => @web.Response::bytes(req.body()), body_limit=2L)
  let seen : Array[@web.RequestOutcome] = []
  let observer : @web.RequestObserver = outcome => seen.push(outcome)
  let started = 10L

  let normal = PendingRequest::new(_ => app, [
    (":method", "GET"),
    (":scheme", "https"),
    (":path", "/"),
  ])
  let (verb, path, route_pattern, kind) = normal.outcome_meta()
  assert_eq((verb, path, route_pattern), ("GET", "/", Some("/")))
  assert_eq(kind.label(), "completed")
  assert_eq(normal.dispatch().1.inner().status().code, 200)
  record_h3_completion(
    Some(observer),
    started,
    verb,
    path,
    200,
    kind,
    route_pattern,
  )
  assert_eq(seen.length(), 1)
  assert_eq(seen[0].verb, "GET")
  assert_eq(seen[0].path, "/")
  assert_eq(seen[0].status, 200)
  assert_eq(seen[0].route_pattern, Some("/"))
  assert_eq(seen[0].peer, None)

  let invalid = PendingRequest::new(_ => app, [
    (":method", "GET"),
    (":path", "/"),
  ])
  let (verb, path, route_pattern, kind) = invalid.outcome_meta()
  assert_eq((verb, path, route_pattern), ("GET", "/", None))
  assert_eq(kind.label(), "parse_error")
  assert_eq(invalid.dispatch().1.inner().status().code, 400)
  record_h3_completion(Some(observer), started, verb, path, 400, kind, None)
  assert_eq(seen.length(), 2)
  assert_eq(seen[1].status, 400)
  assert_eq(seen[1].outcome.label(), "parse_error")

  let overflow = PendingRequest::new(_ => app, [
    (":method", "POST"),
    (":scheme", "https"),
    (":path", "/echo"),
  ])
  overflow.append(b"abc")
  let (verb, path, route_pattern, kind) = overflow.outcome_meta()
  assert_eq((verb, path, route_pattern), ("POST", "/echo", Some("/echo")))
  assert_eq(kind.label(), "body_too_large")
  assert_eq(overflow.dispatch().1.inner().status().code, 413)
  record_h3_completion(
    Some(observer),
    started,
    verb,
    path,
    413,
    kind,
    route_pattern,
  )
  assert_eq(seen.length(), 3)
  assert_eq(seen[2].status, 413)
  assert_eq(seen[2].outcome.label(), "body_too_large")
  assert_eq(seen[2].route_pattern, Some("/echo"))

  record_h3_completion(None, started, "GET", "/", 200, kind, route_pattern)
  assert_eq(seen.length(), 3)
}

///|
async test "HTTP/3 rejects a complete over-cap streaming upload as 413 before fallback" {
  let calls = @ref.Ref(0)
  let app = @web.App::new().try_post(
    "/catalog",
    _ => {
      calls.val += 1
      @web.Response::text("saved")
    },
    streaming=true,
    body_limit=4L,
  )
  let base = [
    (":method", "POST"),
    (":scheme", "https"),
    (":authority", "localhost"),
    (":path", "/catalog"),
  ]
  let over = PendingRequest::new(
    _ => app,
    base.copy()..push(("content-length", "5")),
  )
  over.admit_stream(@async.Cond())
  assert_true(over.inbound is None)
  over.append(b"books")
  assert_true(over.overflow)
  assert_eq(over.outcome_meta().3.label(), "body_too_large")
  assert_eq(over.dispatch().1.inner().status().code, 413)
  assert_eq(calls.val, 0)
  // An unadmitted streaming request without overflow still follows the
  // existing unsupported path, rather than being reported as too large.
  let unavailable = PendingRequest::new(_ => app, base)
  assert_eq(unavailable.dispatch().1.inner().status().code, 501)
  assert_eq(calls.val, 0)
}
