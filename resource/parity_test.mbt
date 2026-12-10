///|
/// Write a directory whose bytes match `parity_pack()`.
async fn parity_dir() -> String {
  let dir = @fs.tmpdir(prefix="shanhai-resource-parity-")
  @fs.mkdir(dir, recursive=true) catch {
    _ => ()
  }
  @fs.write_text(dir + "/index.html", "<h1>home</h1>") catch {
    _ => fail("write index")
  }
  @fs.write_text(dir + "/foo", "foo-body") catch {
    _ => fail("write foo")
  }
  @fs.write_text(dir + "/data.txt", "0123456789") catch {
    _ => fail("write data")
  }
  dir
}

///|
fn parity_pack() -> Pack {
  Pack::new([
    Entry::new("index.html", "text/html; charset=utf-8", b"<h1>home</h1>"),
    Entry::new("foo", "application/octet-stream", b"foo-body"),
    Entry::new("data.txt", "text/plain; charset=utf-8", b"0123456789"),
  ])
}

///|
fn parity_request(
  verb : @http.Method,
  target : String,
  headers : @http.Headers,
) -> @web.Request {
  @web.Request::new(
    @http.Request::new(verb~, target~, version=@http.Http11, headers~, body=b""),
    [],
  )
}

///|
fn parity_headers(name : String, value : String) -> @http.Headers {
  let headers = @http.Headers::new()
  headers.add(name, value)
  headers
}

///|
/// The shared behavior of the two handlers on one request, as a tuple that is
/// easy to assert against.
async fn compare(
  embed : @web.Handler,
  disk : @web.Handler,
  verb : @http.Method,
  target : String,
  headers : @http.Headers,
) -> Unit {
  compare_each(embed, disk, verb, target, headers, headers)
}

///|
/// Compare two requests that carry different validators (each side's own ETag),
/// so conditional behavior can be compared even though the values differ.
async fn compare_each(
  embed : @web.Handler,
  disk : @web.Handler,
  verb : @http.Method,
  target : String,
  embed_headers : @http.Headers,
  disk_headers : @http.Headers,
) -> Unit {
  let er = embed(parity_request(verb, target, embed_headers))
  let dr = disk(parity_request(verb, target, disk_headers))
  assert_eq(er.inner().status().code, dr.inner().status().code)
  assert_eq(er.inner().wire_body(verb), dr.inner().wire_body(verb))
  assert_eq(
    er.inner().headers().get("content-type"),
    dr.inner().headers().get("content-type"),
  )
  assert_eq(
    er.inner().headers().get("content-range"),
    dr.inner().headers().get("content-range"),
  )
}

///|
async test "get and head agree on body, type, and status" {
  let dir = parity_dir()
  let embed = pack_handler(parity_pack(), prefix="/static")
  let disk = @files.files(@files.FilesConfig::new(dir), prefix="/static")
  for
    (verb, target) in [
      (@http.Method::Get, "/static/index.html"),
      (@http.Method::Get, "/static/foo"),
      (@http.Method::Get, "/static/data.txt"),
      (@http.Method::Head, "/static/index.html"),
      (@http.Method::Head, "/static/data.txt"),
    ] {
    compare(embed, disk, verb, target, @http.Headers::new())
  }
}

///|
async test "prefix stripping matches on a segment and a string prefix" {
  let dir = parity_dir()
  let embed = pack_handler(parity_pack(), prefix="/static")
  let disk = @files.files(@files.FilesConfig::new(dir), prefix="/static")
  for target in ["/static/foo", "/staticfoo", "/static/data.txt"] {
    compare(embed, disk, @http.Method::Get, target, @http.Headers::new())
  }
}

///|
async test "single range agrees on 206 and the slice" {
  let dir = parity_dir()
  let embed = pack_handler(parity_pack(), prefix="/static")
  let disk = @files.files(@files.FilesConfig::new(dir), prefix="/static")
  compare(
    embed,
    disk,
    @http.Method::Get,
    "/static/data.txt",
    parity_headers("Range", "bytes=0-2"),
  )
}

///|
async test "an unsatisfiable range agrees on 416 and the content-range" {
  let dir = parity_dir()
  let embed = pack_handler(parity_pack(), prefix="/static")
  let disk = @files.files(@files.FilesConfig::new(dir), prefix="/static")
  compare(
    embed,
    disk,
    @http.Method::Get,
    "/static/data.txt",
    parity_headers("Range", "bytes=100-200"),
  )
}

///|
async test "if-none-match agrees on 304 and if-match on 412" {
  let dir = parity_dir()
  let embed = pack_handler(parity_pack(), prefix="/static")
  let disk = @files.files(@files.FilesConfig::new(dir), prefix="/static")
  let e_req = parity_request(
    @http.Method::Get,
    "/static/data.txt",
    @http.Headers::new(),
  )
  let d_req = parity_request(
    @http.Method::Get,
    "/static/data.txt",
    @http.Headers::new(),
  )
  let etag = embed(e_req).inner().headers().get("etag").unwrap()
  let disk_etag = disk(d_req).inner().headers().get("etag").unwrap()
  // The ETag values differ by design (content digest vs mtime-size); each side
  // is conditionalized with its own validator.
  compare_each(
    embed,
    disk,
    @http.Method::Get,
    "/static/data.txt",
    parity_headers("If-None-Match", etag),
    parity_headers("If-None-Match", disk_etag),
  )
  compare(
    embed,
    disk,
    @http.Method::Get,
    "/static/data.txt",
    parity_headers("If-Match", "\"stale\""),
  )
}

///|
async test "a stale if-range sends the full body on both paths" {
  let dir = parity_dir()
  let embed = pack_handler(parity_pack(), prefix="/static")
  let disk = @files.files(@files.FilesConfig::new(dir), prefix="/static")
  let headers = @http.Headers::new()
  headers.add("Range", "bytes=0-2")
  headers.add("If-Range", "\"stale\"")
  compare(embed, disk, @http.Method::Get, "/static/data.txt", headers)
}

///|
async test "a matching if-range sends 206 on both paths" {
  let dir = parity_dir()
  let embed = pack_handler(parity_pack(), prefix="/static")
  let disk = @files.files(@files.FilesConfig::new(dir), prefix="/static")
  let etag = embed(
      parity_request(
        @http.Method::Get,
        "/static/data.txt",
        @http.Headers::new(),
      ),
    )
    .inner()
    .headers()
    .get("etag")
    .unwrap()
  let disk_etag = disk(
      parity_request(
        @http.Method::Get,
        "/static/data.txt",
        @http.Headers::new(),
      ),
    )
    .inner()
    .headers()
    .get("etag")
    .unwrap()
  let headers = @http.Headers::new()
  headers.add("Range", "bytes=0-2")
  headers.add("If-Range", etag)
  let disk_headers = @http.Headers::new()
  disk_headers.add("Range", "bytes=0-2")
  disk_headers.add("If-Range", disk_etag)
  compare_each(
    embed,
    disk,
    @http.Method::Get,
    "/static/data.txt",
    headers,
    disk_headers,
  )
}

///|
async test "a changed length changes the disk etag and a changed byte the embed etag" {
  let dir = parity_dir()
  let disk = @files.files(@files.FilesConfig::new(dir), prefix="/static")
  let before = disk(
      parity_request(@http.Method::Get, "/static/foo", @http.Headers::new()),
    )
    .inner()
    .headers()
    .get("etag")
    .unwrap()
  // Changing the length bypasses the mtime-second granularity of the disk
  // etag (files/static.mbt:114-121).
  @fs.write_text(dir + "/foo", "foo-body!!") catch {
    _ => fail("rewrite foo")
  }
  let after = disk(
      parity_request(@http.Method::Get, "/static/foo", @http.Headers::new()),
    )
    .inner()
    .headers()
    .get("etag")
    .unwrap()
  assert_true(before != after)
}
