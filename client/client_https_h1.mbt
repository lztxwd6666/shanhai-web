///|
/// One buffered HTTP/1 request on an already negotiated byte stream.
/// The caller owns the TLS connection and deadline. Persistent response
/// framing is necessary, but not sufficient, to return it to an idle pool.
async fn https_client_h1_exchange(
  verb : @http.Method,
  url : Url,
  headers : @http.Headers,
  write : async (Bytes) -> Unit,
  read : async (Int32) -> Bytes?,
  max_body_bytes : Int32,
  body~ : Bytes = b"",
) -> (HttpForwardExchangeResult, Bool) {
  let request = @buffer.Buffer()
  let target = if url.query.is_empty() {
    url.path
  } else {
    url.path + "?" + url.query
  }
  @http.encode_request_head(request, verb, target, @http.Http11, headers)
  write(request.to_bytes())
  if !body.is_empty() {
    write(body)
  }
  let response = receive_forward_response(
    if verb is @http.Head {
      Head
    } else {
      Get
    },
    read,
    max_body_bytes,
    default_forward_informational_heads,
    true,
    true,
    preserve_chunk_headers=true,
  )
  let persistent = https_client_h1_persistent(verb, response)
  (response, persistent)
}

///|
fn https_client_h1_persistent(
  verb : @http.Method,
  response : HttpForwardExchangeResult,
) -> Bool {
  let head = response.head
  if !response.unread.is_empty() {
    return false
  }
  let tokens = @http.split_list(head.headers.get_all("connection").join(","))
  if tokens.any(token => @http.ascii_eq_ignore_case(token, "close")) {
    return false
  }
  if !head.version.defaults_keep_alive() &&
    !tokens.any(token => @http.ascii_eq_ignore_case(token, "keep-alive")) {
    return false
  }
  (verb is @http.Head ||
  head.status == 204 ||
  head.status == 304 ||
  head.headers.contains("content-length") ||
  @http.framing_of(head.headers, is_request=false) is @http.Chunked) catch {
    _ => false
  }
}

///|
async test "adopted HTTP1 exchange sends origin-form headers and checks reuse" {
  let headers = @http.Headers::new()
  headers.add("Host", "catalog.example")
  headers.add("Accept", "text/plain")
  let mut reads = 0
  let (response, persistent) = https_client_h1_exchange(
    @http.Get,
    Url::parse("https://catalog.example/items?sort=title"),
    headers,
    bytes => {
      assert_eq(
        bytes, b"GET /items?sort=title HTTP/1.1\r\nHost: catalog.example\r\nAccept: text/plain\r\n\r\n",
      )
    },
    _ => {
      reads += 1
      if reads == 1 {
        Some(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nbooks")
      } else {
        None
      }
    },
    5,
  )
  assert_eq(response.body, b"books")
  assert_true(persistent)
}

///|
async test "adopted HTTP1 reads chunked and close-delimited responses and retains cookies" {
  for
    (wire, reusable) in [
      (
        b"HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload\r\n\r\nHTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nSet-Cookie: theme=light\r\n\r\n2\r\nbo\r\n3\r\noks\r\n0\r\n\r\n",
        true,
      ),
      (b"HTTP/1.1 200 OK\r\nSet-Cookie: theme=light\r\n\r\nbooks", false),
    ] {
    let mut offset = 0
    let (response, persistent) = https_client_h1_exchange(
      @http.Get,
      Url::parse("https://catalog.example/items"),
      @http.Headers::new(),
      _ => (),
      limit => {
        if offset == wire.length() {
          return None
        }
        let end = offset + limit.min(7).min(wire.length() - offset)
        let part = wire[offset:end].to_owned()
        offset = end
        Some(part)
      },
      5,
    )
    assert_eq(response.body, b"books")
    assert_eq(response.head.headers.get("set-cookie"), Some("theme=light"))
    assert_eq(persistent, reusable)
  }
}

///|
async test "adopted HTTP1 posts a form and reads a completed creation receipt" {
  let headers = @http.Headers::new()
  let form = b"title=Atlas"
  headers.add("Host", "catalog.example")
  headers.add("Content-Type", "application/x-www-form-urlencoded")
  headers.add("Content-Length", form.length().to_string())
  let writes = []
  let mut reads = 0
  let (response, persistent) = https_client_h1_exchange(
    @http.Post,
    Url::parse("https://catalog.example/books"),
    headers,
    bytes => writes.push(bytes),
    limit => {
      reads += 1
      guard reads == 1 else { fail("read past the creation receipt") }
      let wire = b"HTTP/1.1 201 Created\r\nLocation: /books/42\r\nContent-Length: 7\r\nConnection: close\r\n\r\ncreated"
      assert_true(wire.length() <= limit)
      Some(wire)
    },
    7,
    body=form,
  )
  assert_eq(writes, [
    b"POST /books HTTP/1.1\r\nHost: catalog.example\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: 11\r\n\r\n",
    form,
  ])
  assert_eq(reads, 1)
  assert_eq(response.head.status, 201)
  assert_eq(response.head.headers.get("Location"), Some("/books/42"))
  assert_eq(response.body, b"created")
  assert_eq(response.unread, b"")
  assert_false(persistent)
}
