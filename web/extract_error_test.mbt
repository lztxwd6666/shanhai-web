///|
/// A malformed query string is the client's mistake. It must surface as a 400,
/// not as the codec's `UriError` (which the service boundary turns into a 500).
async test "a malformed query is a 400, not a 500" {
  let inner = @http.Request::new(
    verb=Get,
    target="/search?q=%ZZ",
    version=Http11,
    headers=@http.Headers::new(),
    body=b"",
  )
  let req = Request::new(inner, [])
  let svc = Service::new("search", r => {
    ignore(r.query())
    Response::text("ok")
  })
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 400)
}

///|
/// An over-cap streamed body must reach the client as 413, not 500. This is
/// the `Payload::read_all` path a streaming route uses.
async test "an over-cap payload is a 413, not a 500" {
  let chunks = @ref.Ref([b"0123456789", b"abcdefghij"])
  let payload = Payload::new(read=fn(_max) {
    match chunks.val {
      [x, .. rest] => {
        chunks.val = rest.to_owned()
        Some(x)
      }
      _ => None
    }
  })
  let inner = @http.Request::new(
    verb=Post,
    target="/upload",
    version=Http11,
    headers=@http.Headers::new(),
    body=b"",
  )
  let req = Request::new(inner, []).with_payload(payload)
  let svc = Service::new("upload", r => {
    let p = r.body_stream().unwrap()
    ignore(p.read_all(limit=5L))
    Response::text("ok")
  })
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 413)
}

///|
async test "typed text and JSON distinguish streamed from invalid buffered input" {
  let services = [
    Service::new("text", r => {
      let value : String = extract(r)
      Response::text(value)
    }),
    Service::new("json", r => {
      let value : Json[Int32] = extract(r)
      Response::json(value.value())
    }),
  ]
  let buffered = Request::new(
    @http.Request::new(
      verb=Post,
      target="/echo",
      version=Http11,
      headers=@http.Headers::new(),
      body=b"42",
    ),
    [],
  )
  let reads = @ref.Ref(0)
  let streamed = buffered
    .with_body(b"")
    .with_payload(
      Payload::new(read=fn(_) {
        reads.val = reads.val + 1
        Some(b"42")
      }),
    )
  let messages = []
  for svc in services {
    let response = svc.call_or_error(streamed)
    assert_eq(response.inner().status().code, 400)
    messages.push(@utf8.decode(response.inner().body().bytes_of()))
    let invalid = svc.call_or_error(buffered.with_body(b"\xff"))
    assert_eq(invalid.inner().status().code, 400)
    assert_eq(invalid.inner().body().bytes_of(), b"body is not valid UTF-8")
    let ok = svc.call_or_error(buffered)
    assert_eq(ok.inner().status().code, 200)
    assert_eq(ok.inner().body().bytes_of(), b"42")
  }
  assert_eq(reads.val, 0)
  let guidance = "route streams its body; use body_stream() instead of body()"
  assert_eq(messages, [guidance, guidance])
}

///|
/// Typed JSON extraction through `@web.extract` must share the same 2 MiB
/// decoder limit as `Request::json`, not buffer an unbounded body.
async test "typed Json extractor shares the 2 MiB decoder limit" {
  let limit = 2 * 1024 * 1024
  let body = Bytes::from_array(FixedArray::make(limit + 1, b' '))
  let req = Request::new(
    @http.Request::new(
      verb=Post,
      target="/json",
      version=Http11,
      headers=@http.Headers::new(),
      body~,
    ),
    [],
  )
  let svc = Service::new("json", r => {
    let value : Json[Int32] = extract(r)
    Response::json(value.value())
  })
  let res = svc.call_or_error(req)
  assert_eq(res.inner().status().code, 413)
}
