///|
/// This path never consumes caller-supplied origin headers, even once
/// the same Client is configured for verified HTTPS elsewhere.
fn check_forward_stream_request(
  request : Request,
  url : Url,
) -> Unit raise ClientError {
  guard request.verb == "GET" &&
    request.body.is_empty() &&
    request.headers.is_empty() &&
    url.scheme == "http" else {
    raise Io(
      "HTTP forward response streams require a headerless bodyless plain GET",
    )
  }
}

///|
async fn Client::receive_forward_stream(
  self : Client,
  request : Request,
  url : Url,
  proxy : HttpForwardProxy,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
) -> ResponseStreamHead raise ClientError {
  check_forward_stream_request(request, url)
  guard self.timeout_ms > 0 &&
    self.max_body_bytes >= 0L &&
    self.max_body_bytes <= 2147483647L else {
    raise Io("unsupported HTTP forward response stream limits")
  }
  let scoped = self.scoped_cookies is Some(_)
  let origin_cookie = if scoped {
    self.request_cookie_header(url)
  } else {
    None
  }
  let encoded = @buffer.Buffer()
  let route = proxy.write_head_with_auth(
    encoded,
    Get,
    request.url,
    self.proxy_auth,
    origin_cookie?,
  )
  guard route.target.length() + "GET  HTTP/1.1".length() <=
    @http.default_limits.line else {
    raise BadUrl("HTTP forward request target exceeds the wire line limit")
  }
  @async.with_timeout(
    self.timeout_ms,
    () => {
      let conn = connect_http_forward_peer(
        route.proxy_authority,
        self.timeout_ms,
        fallback_other_family=true,
      )
      defer conn.close()
      if @async.is_being_cancelled() {
        @async.pause()
      }
      conn.write_all(encoded.to_bytes()[:])
      let cookies = []
      let head = receive_h1_stream(
        limit => conn.read_some(max_len=limit),
        route.target,
        self.max_body_bytes.to_int(),
        on_head,
        on_chunk,
        proxy_response=true,
        retain_head=raw => {
          if scoped {
            raw.headers.each((name, value) => {
              if @util.eq_ignore_case(name, "set-cookie") {
                cookies.push(value)
              }
            })
          }
        },
      )
      if @async.is_being_cancelled() {
        @async.pause()
      }
      for cookie in cookies {
        self.receive_cookie(url, cookie)
      }
      head
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as err => raise err
    HttpForwardExchangeError::Decode(Delivery(BodyLimitExceeded(limit~, ..))) =>
      raise BodyTooLarge(limit)
    _ => {
      if @async.is_being_cancelled() {
        @async.pause()
      }
      raise Io("HTTP forward response stream failed")
    }
  }
}

///|
test "forward response streaming accepts only a plain headerless bodyless GET" {
  let request = Request::new(verb="GET", url="http://catalog.test/report")
  check_forward_stream_request(request, Url::parse(request.url))
  for
    unsupported in [
      request.header("Accept", "text/csv"),
      request.header("Authorization", "Bearer fixture"),
      request.header("Cookie", "theme=light"),
      request.header("X-Report", "present"),
      request.body(b"report"),
      { ..request, verb: "HEAD", },
      Request::new(verb="GET", url="https://catalog.test/report"),
    ] {
    let result = Ok(
      check_forward_stream_request(unsupported, Url::parse(unsupported.url)),
    ) catch {
      _ => Err(())
    }
    assert_true(result is Err(_))
  }
}
