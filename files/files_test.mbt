///|
/// End-to-end tests over a temporary directory.
async fn write_fixture(dir : String) -> Unit {
  @fs.write_text(dir + "/index.html", "<h1>home</h1>") catch {
    _ => fail("write index")
  }
  @fs.write_text(dir + "/app.css", "body { color: red }") catch {
    _ => fail("write css")
  }
  @fs.write_text(dir + "/data.txt", "0123456789") catch {
    _ => fail("write data")
  }
}

///|
async test "serves index for directory" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let res = handler(req)
  assert_eq(res.inner().status().code, 200)
  assert_eq(
    res.inner().headers().get("content-type"),
    Some("text/html; charset=utf-8"),
  )
}

///|
async test "serves a file with mime and etag" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/app.css",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let res = handler(req)
  assert_eq(res.inner().status().code, 200)
  assert_eq(
    res.inner().headers().get("content-type"),
    Some("text/css; charset=utf-8"),
  )
  assert_true(res.inner().headers().get("etag") is Some(_))
}

///|
async test "range request returns 206" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let h = @http.Headers::new()
  h.add("Range", "bytes=2-5")
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/data.txt",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let res = handler(req)
  assert_eq(res.inner().status().code, 206)
  assert_eq(res.inner().headers().get("content-range"), Some("bytes 2-5/10"))
  match res.inner().body() {
    @http.Body::Bytes(b) => assert_eq(b, b"2345")
    @http.Body::Empty => fail("expected range body")
  }
}

///|
async test "traversal is forbidden" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/../etc/passwd",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let res = handler(req)
  assert_eq(res.inner().status().code, 403)
}

///|
async test "missing file is 404" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/nope.txt",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  assert_eq(handler(req).inner().status().code, 404)
}

///|
async test "conditional get gets 304" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let first = handler(
    @web.Request::new(
      @http.Request::new(
        verb=Get,
        target="/app.css",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  let etag = first.inner().headers().get("etag").unwrap_or("")
  let h = @http.Headers::new()
  h.add("If-None-Match", etag)
  let second = handler(
    @web.Request::new(
      @http.Request::new(
        verb=Get,
        target="/app.css",
        version=@http.Http11,
        headers=h,
        body=b"",
      ),
      [],
    ),
  )
  assert_eq(second.inner().status().code, 304)
}

///|
async test "unsatisfiable range is 416" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let h = @http.Headers::new()
  h.add("Range", "bytes=100-200")
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/data.txt",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  assert_eq(handler(req).inner().status().code, 416)
}

///|
async test "directory listing when enabled" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  @fs.remove(dir + "/index.html") catch {
    _ => ()
  }
  let base = FilesConfig::new(dir)
  let handler = files({ ..base, listing: true, })
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let res = handler(req)
  assert_eq(res.inner().status().code, 200)
  match res.inner().body() {
    @http.Body::Bytes(b) =>
      assert_true(@utf8.decode_lossy(b).contains("app.css"))
    @http.Body::Empty => fail("expected listing")
  }
}

///|
async test "mount prefix is stripped" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir), prefix="/static")
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/static/app.css",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  assert_eq(handler(req).inner().status().code, 200)
}

///|
async test "multiple ranges produce multipart/byteranges" {
  let dir = @fs.tmpdir(prefix="shanhai-files-")
  defer @fs.remove(dir, recursive=true)
  write_fixture(dir)
  let handler = files(FilesConfig::new(dir))
  let h = @http.Headers::new()
  h.add("Range", "bytes=0-1,4-5")
  let req = @web.Request::new(
    @http.Request::new(
      verb=Get,
      target="/data.txt",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let res = handler(req)
  assert_eq(res.inner().status().code, 206)
  let ct = res.inner().headers().get("content-type").unwrap_or("")
  assert_true(ct.has_prefix("multipart/byteranges"))
  let body = @utf8.decode_lossy(res.inner().body().bytes_of())
  assert_eq(
    body.split("Content-Type: text/plain; charset=utf-8\r\n").collect().length(),
    3,
  )
  // "0123456789": 0-1 is "01", 4-5 is "45".
  assert_true(body.contains("Content-Range: bytes 0-1/10"))
  assert_true(body.contains("Content-Range: bytes 4-5/10"))
  assert_true(body.contains("\r\n\r\n01\r\n"))
  assert_true(body.contains("\r\n\r\n45\r\n"))
  // The final line is the closing boundary, `--<boundary>--`.
  assert_true(body.contains("--\r\n"))
}
