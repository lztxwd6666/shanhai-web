///|
test "coding names, aliases and quality parameter names are case insensitive" {
  for field in ["GZip", "BR, X-GZIP", "gzip; Q=0.001", "gzip;q=1.000"] {
    assert_eq(negotiate(field), "gzip", msg=field)
  }
  assert_eq(negotiate("GZip; Q=0"), "identity")
}

///|
test "explicit coding weights take precedence over wildcard and aliases" {
  assert_eq(negotiate("*;q=0.3"), "gzip")
  assert_eq(negotiate("br, *"), "gzip")
  assert_eq(negotiate("gzip;q=0, *"), "identity")
  assert_eq(negotiate("*, x-gzip;q=0"), "identity")
  assert_eq(negotiate("*;q=0, gzip;q=0.1"), "gzip")
  assert_eq(negotiate("gzip;q=0.3, identity;q=0.5"), "identity")
  assert_eq(negotiate("identity;q=0.3, gzip;q=0.3"), "gzip")
  assert_eq(negotiate("gzip;q=0, x-gzip"), "identity")
  assert_eq(negotiate("gzip, x-gzip;q=0"), "identity")
  assert_eq(negotiate("gzip;q=0.1, gzip;q=0.9, identity;q=0.5"), "gzip")
  assert_eq(negotiate("gzip;q=0.9, gzip;q=0.1, identity;q=0.5"), "gzip")
}

///|
test "malformed or partial weights never imply consent to gzip" {
  for weight in ["", "0.0001", "1.001", "2", "-1", "other", "0.5;q=1"] {
    assert_eq(negotiate("gzip;q=" + weight), "identity", msg=weight)
  }
  assert_eq(negotiate("gzip;other=1"), "identity")
  let header = "br, gzip;Q=0.001"
  for i in 0..<=header.length() {
    let result = negotiate(header[:i])
    assert_eq(
      result,
      if i == 8 || i == header.length() {
        "gzip"
      } else {
        "identity"
      },
    )
  }
}

///|
async test "app negotiates all Accept-Encoding fields before transforming" {
  let app = @web.App::new()
    .wrap(compress())
    .get("/", _ => @web.Response::text(big_text()))
  for
    (fields, expected) in [
      ([("Accept-Encoding", "br"), ("accept-encoding", "gzip")], Some("gzip")),
      ([("Accept-Encoding", "gzip"), ("Accept-Encoding", "x-gzip;q=0")], None),
      (
        [("Accept-Encoding", "gzip;q=0.5"), ("Accept-Encoding", "identity")],
        None,
      ),
      ([], None),
    ] {
    let res = app.handle(comp_req(fields))
    assert_eq(res.inner().headers().get("Content-Encoding"), expected)
    assert_eq(res.inner().headers().get_all("Vary"), ["Accept-Encoding"])
  }
}

///|
async test "gzip marks the encoded variant weak and preserves the original" {
  let wire = @http.Response::new(@http.Status::new(200, "Custom"))
    .with_text(big_text())
    .with_header("ETag", "\"revision-1\"")
    .with_header("X-Info", "first")
    .with_header("X-Info", "second")
  let original = @web.Response::wrap(wire)
  let encoded = run_compress(original)
  assert_eq(encoded.inner().headers().get("ETag"), Some("W/\"revision-1\""))
  assert_eq(encoded.inner().status().reason, "Custom")
  assert_eq(encoded.inner().headers().get_all("X-Info"), ["first", "second"])
  assert_eq(original.inner().headers().get("ETag"), Some("\"revision-1\""))
  let weak = run_compress(
    @web.Response::text(big_text()).header("ETag", "W/\"x\""),
  )
  assert_eq(weak.inner().headers().get("ETag"), Some("W/\"x\""))
}

///|
async test "compression leaves signed, digested and already compressed media alone" {
  for
    (name, value) in [
      ("Content-Digest", "sha-256=:sample:"),
      ("Repr-Digest", "sha-256=:sample:"),
      ("Content-MD5", "sample"),
      ("Digest", "sha-256=sample"),
      ("Signature", "sample=:value:"),
      ("Content-Type", "Image/PNG; name=image.png"),
    ] {
    let body = @utf8.encode(big_text())
    let res = run_compress(@web.Response::bytes(body).header(name, value))
    assert_eq(res.inner().body().bytes_of(), body, msg=name)
    assert_eq(res.inner().headers().get(name), Some(value))
    assert_eq(res.inner().headers().get("Content-Encoding"), None)
  }
}

///|
async test "compression leaves a connection takeover and a stream intact" {
  let takeover = @web.Response::text(big_text()).upgrade((_, _) => ())
  let unchanged = run_compress(takeover)
  assert_true(unchanged.take_upgrade() is Some(_))
  assert_eq(unchanged.inner().headers().get("content-encoding"), None)
  let stream = run_compress(@web.Response::stream(_ => (), length=2000L))
  assert_true(stream.is_streaming())
  assert_eq(stream.stream_length(), Some(2000L))
  assert_eq(stream.inner().headers().get("content-encoding"), None)
}

///|
async test "gzip without a media type preserves raw binary bytes" {
  let body = @utf8.encode(big_text())
  let encoded = run_compress(@web.Response::bytes(body))
  assert_eq(encoded.inner().headers().get("Content-Encoding"), Some("gzip"))
  assert_eq(@gzip.decompress(encoded.inner().body().bytes_of()), body)
}
