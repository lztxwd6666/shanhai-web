///|
/// Compression must not rewrite a partial response, must not emit two
/// Content-Length fields, and must honour `Cache-Control: no-transform`
/// (RFC 9110 §7.6, §8.4, §14.4).

///|
fn comp_req(headers : Array[(String, String)]) -> @web.Request {
  let h = @http.Headers::new()
  for pair in headers {
    let (name, value) = pair
    h.add(name, value)
  }
  @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
}

///|
fn big_text() -> String {
  let out = @buffer.Buffer()
  for _ in 0..<200 {
    out.write_string_utf8("0123456789")
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
async fn run_compress(res : @web.Response) -> @web.Response {
  let layer = compress(config=CompressConfig::default())
  let req = comp_req([("Accept-Encoding", "gzip")])
  let next = @web.Service::new("ok", _r => res)
  (layer.func)(req, next)
}

///|
async test "a 206 response is not compressed" {
  let res = @web.Response::wrap(
    @http.Response::builder(206)
    .with_body(@utf8.encode(big_text()))
    .with_header("Content-Range", "bytes 0-1999/5000"),
  )
  let out = run_compress(res)
  assert_eq(out.inner().status().code, 206)
  assert_eq(out.inner().headers().get("content-encoding"), None)
  assert_eq(out.inner().body().bytes_of().length(), 2000)
}

///|
async test "compression leaves exactly one Content-Length" {
  let body = @utf8.encode(big_text())
  let res = @web.Response::wrap(
    @http.Response::builder(200)
    .with_body(body)
    .with_header("Content-Length", body.length().to_string()),
  )
  let out = run_compress(res)
  assert_eq(out.inner().headers().get("content-encoding"), Some("gzip"))
  assert_eq(out.inner().headers().get_all("content-length").length(), 1)
}

///|
async test "no-transform disables compression" {
  let res = @web.Response::wrap(
    @http.Response::builder(200)
    .with_body(@utf8.encode(big_text()))
    .with_header("Cache-Control", "no-transform, max-age=60"),
  )
  let out = run_compress(res)
  assert_eq(out.inner().headers().get("content-encoding"), None)
  assert_eq(out.inner().body().bytes_of().length(), 2000)
}

///|
async test "gzip transformation does not advertise identity byte ranges" {
  let response = @web.Response::text(big_text()).header(
    "Accept-Ranges", "bytes",
  )
  let gzip = run_compress(response).inner()
  assert_eq(gzip.headers().get("Content-Encoding"), Some("gzip"))
  assert_eq(gzip.headers().get("Accept-Ranges"), None)
  let identity = compress()
  let passthrough = (identity.func)(
    comp_req([("Accept-Encoding", "identity")]),
    @web.Service::new("identity", _ => response),
  )
  assert_eq(passthrough.inner().headers().get("Accept-Ranges"), Some("bytes"))
  let preencoded = run_compress(response.header("Content-Encoding", "br")).inner()
  assert_eq(preencoded.headers().get("Accept-Ranges"), Some("bytes"))
}
