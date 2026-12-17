///|
async fn scripted_catalog_redirect(
  url : Url,
  location~ : String = "/catalog?sort=title",
) -> @http2.ClientBufferedResponseWithTrailers {
  let status = if url.path == "/library" { 308 } else { 200 }
  let fields : Array[@http2.Field] = if status == 308 {
    [{ name: "location", value: location, }]
  } else {
    []
  }
  let bytes = @http2.server_settings_frame() +
    @http2.encode_response(
      1,
      status,
      fields,
      if status == 308 {
        b""
      } else {
        b"books"
      },
      max_frame_size=16384,
    )
  let mut offset = 0
  http2_get_once_detailed(
    url,
    write=_ => (),
    read=limit => {
      let chunk = bytes[offset:offset + limit].to_owned()
      offset += limit
      Some(chunk)
    },
    max_body_bytes=5,
    timeout_ms=1000,
  )
}

///|
async test "bounded HTTP/2 redirect follows an ordinary catalog move on the same origin" {
  let calls = []
  let result = follow_http2_same_origin_redirects(
    Url::parse("http://catalog.example/library"),
    max_hops=1,
    exchange=url => {
      calls.push((url.authority, url.path, url.query))
      scripted_catalog_redirect(url)
    },
  )
  assert_eq(calls, [
    ("catalog.example", "/library", ""),
    ("catalog.example", "/catalog", "sort=title"),
  ])
  assert_eq(result.url.query, "sort=title")
  assert_eq(result.redirects, 1)
  assert_eq(result.response.response.body, b"books")
}

///|
async test "bounded HTTP/2 redirect does not make a second exchange past the hop cap" {
  let mut calls = 0
  let stopped = try {
    ignore(
      follow_http2_same_origin_redirects(
        Url::parse("http://catalog.example/library"),
        max_hops=0,
        exchange=url => {
          calls += 1
          scripted_catalog_redirect(url)
        },
      ),
    )
    false
  } catch {
    Http2RedirectError::HopLimit => true
    _ => false
  }
  assert_true(stopped)
  assert_eq(calls, 1)
}

///|
async test "ordinary HTTP/2 redirect to another catalog does not invoke its callback" {
  let mut calls = 0
  let stopped = try {
    ignore(
      follow_http2_same_origin_redirects(
        Url::parse("http://catalog.example/library"),
        max_hops=1,
        exchange=url => {
          calls += 1
          scripted_catalog_redirect(
            url,
            location="http://archive.example/books",
          )
        },
      ),
    )
    false
  } catch {
    Http2RedirectError::CrossOrigin => true
    _ => false
  }
  assert_true(stopped)
  assert_eq(calls, 1)
}
