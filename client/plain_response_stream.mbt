///|
/// Direct trusted HTTP is selected only by the caller's explicit URL. No
/// configured proxy, credential header, or cookie jar is used on this path.
fn Client::direct_http_stream_transport_ok(self : Client, url : Url) -> Bool {
  url.scheme == "http" &&
  self.connect_proxy is None &&
  self.forward_proxy is None &&
  self.timeout_ms > 0 &&
  self.max_body_bytes >= 0L &&
  self.max_body_bytes <= 2147483647L &&
  url.port > 0 &&
  url.port <= 65535 &&
  url.authority.length() <= 1024 &&
  @http.normalize_host(url.authority) is Some(_) &&
  url.path.has_prefix("/") &&
  (url.path + url.query).iter().all(c => c >= '!' && c <= '~')
}

///|
fn Client::direct_http_stream_accept(
  self : Client,
  request : Request,
  url : Url,
) -> String? raise ClientError {
  let target_length = url.path.length() +
    (if url.query.is_empty() { 0 } else { 1 + url.query.length() })
  guard self.direct_http_stream_transport_ok(url) &&
    target_length + "GET  HTTP/1.1".length() <= @http.default_limits.line else {
    raise Io("unsupported direct HTTP response stream request")
  }
  let (accept, authorization) = response_stream_metadata(request)
  guard authorization is None else {
    raise Io("direct HTTP response streams accept only optional Accept")
  }
  accept
}

///|
async fn Client::receive_direct_http_stream(
  self : Client,
  request : Request,
  url : Url,
  on_head : async (ResponseStreamHead) -> Unit,
  on_chunk : async (BytesView) -> Unit,
) -> ResponseStreamHead raise ClientError {
  let accept = self.direct_http_stream_accept(request, url)
  let encoded = encode_h1_stream_get(url, accept, None)
  @async.with_timeout(
    self.timeout_ms,
    () => {
      let raw = connect_plain_origin(url, self.timeout_ms)
      defer @server.Transport::close(raw)
      if @async.is_being_cancelled() {
        @async.pause()
      }
      @server.Transport::write_all(raw, encoded[:])
      receive_h1_stream(
        limit => @server.Transport::read_some(raw, max_len=limit),
        url.to_string(),
        self.max_body_bytes.to_int(),
        on_head,
        on_chunk,
      )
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
      raise Io("direct HTTP response stream failed")
    }
  }
}

///|
test "direct HTTP response stream admission preserves proxy and header boundaries" {
  let request = Request::new(verb="GET", url="http://catalog.test/report")
  let url = Url::parse(request.url)
  let client = Client::new()
  assert_eq(client.direct_http_stream_accept(request, url), None)
  assert_eq(
    client.direct_http_stream_accept(request.header("aCcEpT", "text/csv"), url),
    Some("text/csv"),
  )
  for
    unsupported in [
      request.header("Authorization", "Bearer fixture"),
      request.header("Cookie", "theme=stored"),
      request.header("Proxy-Authorization", "Basic Zml4dHVyZQ=="),
      request.header("X-Request-Id", "report.42"),
      request.body(b"data"),
      { ..request, verb: "POST", },
    ] {
    assert_true(
      (Ok(client.direct_http_stream_accept(unsupported, url)) catch {
        _ => Err(())
      })
      is Err(_),
    )
  }
  let proxy = HttpForwardProxy::parse("http://127.0.0.1:1")
  for
    blocked in [
      client.http_forward_proxy(proxy),
      client.https_connect_proxy(proxy),
      client.timeout_ms(0),
      client.max_body_bytes(-1L),
    ] {
    assert_true(
      (Ok(blocked.direct_http_stream_accept(request, url)) catch {
        _ => Err(())
      })
      is Err(_),
    )
  }
}
