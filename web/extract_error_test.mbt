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
