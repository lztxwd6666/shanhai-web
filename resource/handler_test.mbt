///|
/// The pack every handler test serves.
fn pack_fixture() -> Pack {
  Pack::new([
    Entry::new("index.html", "text/html; charset=utf-8", b"<h1>home</h1>"),
    Entry::new("app.css", "text/css; charset=utf-8", b"body{color:red}"),
    Entry::new("data.txt", "text/plain; charset=utf-8", b"0123456789"),
  ])
}

///|
/// One request with the given method, target, and headers.
fn request(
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
fn with_header(name : String, value : String) -> @http.Headers {
  let headers = @http.Headers::new()
  headers.add(name, value)
  headers
}

///|
async test "get serves the entry with its type and etag" {
  let handler = pack_handler(pack_fixture())
  let res = handler(request(Get, "/app.css", @http.Headers::new()))
  assert_eq(res.inner().status().code, 200)
  assert_eq(res.inner().body().bytes_of(), b"body{color:red}")
  assert_eq(
    res.inner().headers().get("content-type"),
    Some("text/css; charset=utf-8"),
  )
  assert_eq(
    res.inner().headers().get("etag"),
    Some("\"15c42ab7768d955ec0667195e339104557827893b16cc3e7412c76e7c2fcd371\""),
  )
}

///|
async test "head reaches the handler and the body is suppressed on the wire" {
  let handler = pack_handler(pack_fixture())
  let res = handler(request(Head, "/data.txt", @http.Headers::new()))
  assert_eq(res.inner().status().code, 200)
  let head_only = res.inner().wire_body(Head)
  assert_eq(head_only, b"")
}

///|
async test "sanitize failures are 403" {
  let handler = pack_handler(pack_fixture())
  for target in ["/%2e%2e/secret.txt", "/a\\b", "/../x", "/a\u{0}b"] {
    let res = handler(request(Get, target, @http.Headers::new()))
    assert_eq(res.inner().status().code, 403)
  }
}

///|
async test "an absolute-style path cannot escape the pack and misses as 404" {
  let handler = pack_handler(pack_fixture())
  let res = handler(request(Get, "/etc/passwd", @http.Headers::new()))
  assert_eq(res.inner().status().code, 404)
}

///|
async test "a leading double slash still resolves at the handler layer" {
  let handler = pack_handler(pack_fixture())
  let res = handler(request(Get, "//index.html", @http.Headers::new()))
  assert_eq(res.inner().status().code, 200)
  assert_eq(res.inner().body().bytes_of(), b"<h1>home</h1>")
}

///|
async test "methods other than get and head are 405 with an allow list" {
  let handler = pack_handler(pack_fixture())
  for
    verb in [
      @http.Method::Post,
      @http.Method::Put,
      @http.Method::Delete,
      @http.Method::Options,
      @http.Method::Patch,
    ] {
    let res = handler(request(verb, "/index.html", @http.Headers::new()))
    assert_eq(res.inner().status().code, 405)
    assert_eq(res.inner().headers().get("allow"), Some("GET, HEAD"))
  }
}

///|
async test "if-none-match on the current etag is a bodyless 304" {
  let handler = pack_handler(pack_fixture())
  let first = handler(request(Get, "/app.css", @http.Headers::new()))
  let etag = first.inner().headers().get("etag").unwrap()
  let res = handler(
    request(Get, "/app.css", with_header("If-None-Match", etag)),
  )
  assert_eq(res.inner().status().code, 304)
  assert_eq(res.inner().body().bytes_of(), b"")
  assert_eq(res.inner().headers().get("etag"), Some(etag))
}

///|
async test "if-match with a stale etag is a bodyless 412" {
  let handler = pack_handler(pack_fixture())
  let res = handler(
    request(Get, "/app.css", with_header("If-Match", "\"stale\"")),
  )
  assert_eq(res.inner().status().code, 412)
  assert_eq(res.inner().body().bytes_of(), b"")
}

///|
async test "single range is 206 with content-range and a slice" {
  let handler = pack_handler(pack_fixture())
  let res = handler(
    request(Get, "/data.txt", with_header("Range", "bytes=0-2")),
  )
  assert_eq(res.inner().status().code, 206)
  assert_eq(res.inner().body().bytes_of(), b"012")
  assert_eq(res.inner().headers().get("content-range"), Some("bytes 0-2/10"))
  assert_eq(res.inner().headers().get("content-length"), Some("3"))
}

///|
async test "unsatisfiable and invalid ranges are 416 without a content-type" {
  let handler = pack_handler(pack_fixture())
  for text in ["bytes=100-200", "bytes=L-"] {
    let res = handler(request(Get, "/data.txt", with_header("Range", text)))
    assert_eq(res.inner().status().code, 416)
    assert_eq(res.inner().body().bytes_of(), b"")
    assert_eq(res.inner().headers().get("content-type"), None)
    assert_eq(res.inner().headers().get("content-range"), Some("bytes */10"))
  }
}

///|
async test "a matching if-range allows the range and a stale one does not" {
  let handler = pack_handler(pack_fixture())
  let first = handler(request(Get, "/data.txt", @http.Headers::new()))
  let etag = first.inner().headers().get("etag").unwrap()
  let matching = @http.Headers::new()
  matching.add("Range", "bytes=0-2")
  matching.add("If-Range", etag)
  let ranged = handler(request(Get, "/data.txt", matching))
  assert_eq(ranged.inner().status().code, 206)
  let stale = @http.Headers::new()
  stale.add("Range", "bytes=0-2")
  stale.add("If-Range", "\"stale\"")
  let full = handler(request(Get, "/data.txt", stale))
  assert_eq(full.inner().status().code, 200)
  assert_eq(full.inner().body().bytes_of(), b"0123456789")
  assert_eq(full.inner().headers().get("content-range"), None)
}

///|
async test "a multi-range request falls back to the full 200 body" {
  let handler = pack_handler(pack_fixture())
  let res = handler(
    request(Get, "/data.txt", with_header("Range", "bytes=0-0,2-2")),
  )
  assert_eq(res.inner().status().code, 200)
  assert_eq(res.inner().body().bytes_of(), b"0123456789")
  assert_eq(res.inner().headers().get("content-range"), None)
}

///|
async test "if-modified-since is ignored: there is no last-modified" {
  let handler = pack_handler(pack_fixture())
  let res = handler(
    request(
      Get,
      "/data.txt",
      with_header("If-Modified-Since", "Wed, 21 Oct 2015 07:28:00 GMT"),
    ),
  )
  assert_eq(res.inner().status().code, 200)
  assert_eq(res.inner().headers().get("last-modified"), None)
}

///|
async test "registered on a catch-all, post gets 405 with get, head, options" {
  let app = @web.App::new()
  let app = app.get(
    "/assets/{path:*}",
    pack_handler(pack_fixture(), prefix="/assets"),
  ) catch {
    _ => fail("route registration failed")
  }
  let post = app.handle(
    request(Post, "/assets/index.html", @http.Headers::new()),
  )
  assert_eq(post.inner().status().code, 405)
  let allow = post.inner().headers().get("allow").unwrap()
  for verb in ["GET", "HEAD", "OPTIONS"] {
    assert_true(allow.contains(verb))
  }
}

///|
async test "registered on a catch-all, head falls back to get" {
  let app = @web.App::new()
  let app = app.get(
    "/assets/{path:*}",
    pack_handler(pack_fixture(), prefix="/assets"),
  ) catch {
    _ => fail("route registration failed")
  }
  let head = app.handle(
    request(Head, "/assets/index.html", @http.Headers::new()),
  )
  assert_eq(head.inner().status().code, 200)
  assert_eq(head.inner().body().bytes_of(), b"<h1>home</h1>")
}

///|
async test "a changed byte changes the etag" {
  let one = pack_handler(Pack::new([Entry::new("a.txt", "text/plain", b"one")]))
  let two = pack_handler(Pack::new([Entry::new("a.txt", "text/plain", b"two")]))
  let first = one(request(Get, "/a.txt", @http.Headers::new()))
  let second = two(request(Get, "/a.txt", @http.Headers::new()))
  assert_true(
    first.inner().headers().get("etag") != second.inner().headers().get("etag"),
  )
}

///|
async test "head ignores byte ranges and reports the full embedded asset" {
  let handler = pack_handler(pack_fixture())
  let full = handler(request(Head, "/data.txt", @http.Headers::new())).inner()
  let metadata = []
  for range in ["bytes=0-2", "bytes=100-200"] {
    let head = handler(request(Head, "/data.txt", with_header("Range", range))).inner()
    metadata.push(
      (
        head.status().code,
        head.content_length(),
        head.headers().get("content-range"),
        head.headers().get("etag"),
      ),
    )
    assert_eq(head.wire_body(Head), b"")
  }
  let expected = (200, Some(10L), None, full.headers().get("etag"))
  assert_eq(metadata, [expected, expected])
}

///|
async test "packed GET and HEAD use every If-None-Match field line" {
  let handler = pack_handler(pack_fixture())
  let first = handler(request(Get, "/app.css", @http.Headers::new()))
  let etag = first.inner().headers().get("etag").unwrap()
  for verb in [@http.Method::Get, @http.Method::Head] {
    let obsolete = "\"older\""
    for
      values in [
        [etag],
        ["*"],
        [obsolete + ", W/" + etag],
        [obsolete, "W/" + etag],
      ] {
      let headers = @http.Headers::new()
      for value in values {
        headers.add("If-None-Match", value)
      }
      let response = handler(request(verb, "/app.css", headers)).inner()
      assert_eq(response.status().code, 304, msg=values.join(" | "))
      assert_eq(response.headers().get("etag"), Some(etag))
      assert_true(response.wire_body(verb).is_empty())
    }
    let miss = @http.Headers::new()
    miss.add("If-None-Match", obsolete)
    miss.add("If-None-Match", "\"previous\"")
    let response = handler(request(verb, "/app.css", miss)).inner()
    assert_eq(response.status().code, 200)
    assert_eq(
      response.wire_body(verb),
      if verb is Head {
        b""
      } else {
        b"body{color:red}"
      },
    )
  }
}

///|
async test "packed range unit bytes is case insensitive" {
  let handler = pack_handler(pack_fixture())
  for unit in ["bytes", "BYTES", "Bytes"] {
    let headers = with_header("Range", unit + "=0-2")
    let response = handler(request(Get, "/data.txt", headers)).inner()
    assert_eq(response.status().code, 206, msg=unit)
    assert_eq(response.wire_body(Get), b"012")
    assert_eq(response.headers().get("content-range"), Some("bytes 0-2/10"))
    let head = handler(request(Head, "/data.txt", headers)).inner()
    assert_eq(head.status().code, 200)
    assert_eq(head.wire_body(Head), b"")
    assert_eq(head.headers().get("content-range"), None)
  }
}

///|
async test "packed range unit extensions use the ordinary full response" {
  let handler = pack_handler(pack_fixture())
  let full = handler(request(Get, "/data.txt", @http.Headers::new())).inner()
  let headers = with_header("Range", "items=0-1")
  let response = handler(request(Get, "/data.txt", headers)).inner()
  assert_eq(response.status().code, full.status().code)
  assert_eq(response.wire_body(Get), b"0123456789")
  assert_eq(response.headers().get("content-range"), None)
  assert_eq(
    response.headers().get("content-type"),
    full.headers().get("content-type"),
  )
  assert_eq(response.headers().get("etag"), full.headers().get("etag"))
  assert_eq(response.headers().get("accept-ranges"), Some("bytes"))
}

///|
async test "packed If-Match uses strong validators across field lines" {
  let handler = pack_handler(pack_fixture())
  let first = handler(request(Get, "/app.css", @http.Headers::new())).inner()
  let etag = first.headers().get("etag").unwrap()
  let obsolete = "\"previous\""
  for
    (values, expected) in [
      ([obsolete + ", " + etag], 200),
      ([obsolete, etag], 200),
      ([obsolete, "W/" + etag], 412),
      (["*"], 200),
    ] {
    let headers = @http.Headers::new()
    for value in values {
      headers.add("If-Match", value)
    }
    let response = handler(request(Get, "/app.css", headers)).inner()
    assert_eq(response.status().code, expected, msg=values.join(" | "))
    let body = if expected == 200 { first.wire_body(Get) } else { b"" }
    assert_eq(response.wire_body(Get), body)
  }

  let headers = with_header("If-Match", obsolete)
  headers.add("If-Match", etag)
  headers.add("If-None-Match", etag)
  let response = handler(request(Get, "/app.css", headers)).inner()
  assert_eq(response.status().code, 304)
}
