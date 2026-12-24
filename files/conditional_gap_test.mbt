///|
/// Conditional requests for static files (RFC 9110 §13).
///
/// The handler must evaluate If-Match / If-Unmodified-Since, then
/// If-None-Match with weak comparison over the whole list (and `*`), and only
/// fall back to If-Modified-Since when If-None-Match is absent. A 304 carries
/// the validators. If-Range gates the Range evaluation.

///|
async fn write_cond_fixture(dir : String) -> Unit {
  @fs.write_text(dir + "/data.txt", "0123456789") catch {
    _ => fail("write data")
  }
}

///|
fn cond_req(path : String, headers : Array[(String, String)]) -> @web.Request {
  let h = @http.Headers::new()
  for pair in headers {
    let (name, value) = pair
    h.add(name, value)
  }
  @web.Request::new(
    @http.Request::new(
      verb=Get,
      target=path,
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
}

///|
async fn etag_of(handler : @web.Handler) -> String {
  let res = handler(cond_req("/data.txt", []))
  match res.inner().headers().get("etag") {
    Some(tag) => tag
    None => fail("missing ETag")
  }
}

///|
async test "If-None-Match matches an entry in a list" {
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let tag = etag_of(handler)
  let res = handler(
    cond_req("/data.txt", [("If-None-Match", "\"stale\", " + tag)]),
  )
  assert_eq(res.inner().status().code, 304)
}

///|
async test "If-None-Match matches a weak tag" {
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let tag = etag_of(handler)
  let res = handler(cond_req("/data.txt", [("If-None-Match", "W/" + tag)]))
  assert_eq(res.inner().status().code, 304)
}

///|
async test "If-None-Match star matches an existing resource" {
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let res = handler(cond_req("/data.txt", [("If-None-Match", "*")]))
  assert_eq(res.inner().status().code, 304)
}

///|
async test "If-None-Match star matches a selected regular file without an ETag" {
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  for last_modified in [true, false] {
    let handler = files({
      ..FilesConfig::new(dir),
      etags: false,
      last_modified,
    })
    let condition = [("If-None-Match", "*")]
    let res = handler(cond_req("/data.txt", condition))
    assert_eq(res.inner().status().code, 304)
    assert_eq(res.inner().body().bytes_of(), b"")
    assert_eq(res.inner().headers().get("ETag"), None)
    assert_eq(
      res.inner().headers().get("Last-Modified") is Some(_),
      last_modified,
    )
    assert_eq(
      handler(cond_req("/missing.txt", condition)).inner().status().code,
      404,
    )
    let named = handler(cond_req("/data.txt", [("If-None-Match", "\"v1\"")]))
    assert_eq(named.inner().status().code, 200)
  }
}

///|
async test "If-Modified-Since is ignored when If-None-Match is present" {
  // RFC 9110 §13.2.2: a recipient MUST ignore If-Modified-Since when an
  // If-None-Match is present. A future date must not turn a stale tag into 304.
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let future = @http.format_http_date(@util.now_millis() / 1000L + 86_400L)
  let res = handler(
    cond_req("/data.txt", [
      ("If-None-Match", "\"stale\""),
      ("If-Modified-Since", future),
    ]),
  )
  assert_eq(res.inner().status().code, 200)
}

///|
async test "a 304 carries the ETag validator" {
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let tag = etag_of(handler)
  let res = handler(cond_req("/data.txt", [("If-None-Match", tag)]))
  assert_eq(res.inner().status().code, 304)
  assert_eq(res.inner().headers().get("etag"), Some(tag))
}

///|
async test "If-Match with a wrong tag is 412" {
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let res = handler(cond_req("/data.txt", [("If-Match", "\"wrong\"")]))
  assert_eq(res.inner().status().code, 412)
}

///|
async test "If-Range with a stale tag ignores Range" {
  // RFC 9110 §13.1.5: a range is served only when the validator still matches;
  // otherwise the full representation is returned.
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let res = handler(
    cond_req("/data.txt", [("Range", "bytes=0-3"), ("If-Range", "\"stale\"")]),
  )
  assert_eq(res.inner().status().code, 200)
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "0123456789")
}

///|
async test "If-Range with the current tag serves the range" {
  let dir = @fs.tmpdir(prefix="shanhai-cond-")
  defer @fs.remove(dir, recursive=true)
  write_cond_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let tag = etag_of(handler)
  let res = handler(
    cond_req("/data.txt", [("Range", "bytes=0-3"), ("If-Range", tag)]),
  )
  assert_eq(res.inner().status().code, 206)
  assert_eq(@utf8.decode_lossy(res.inner().body().bytes_of()), "0123")
}
