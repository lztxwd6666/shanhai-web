///|
/// Send one headerless, bodyless GET or HEAD via an explicit plain HTTP proxy.
/// Dial only the selected proxy (one TCP attempt to the first DNS result or
/// literal address). The destination supplies the absolute-form target and
/// Host, and must be plain HTTP. The Client deadline includes proxy
/// resolution, connect, write and read; the response cap also applies.
/// Bodyless, fixed-length, and plain chunked responses are supported. The
/// decoded body omits trailers and consumed chunk framing. The connection is
/// closed after either outcome. When configured, Client::proxy_auth adds
/// Proxy-Authorization only to the proxy request; a 407 is reported as a
/// Connect error. No redirect, cookies, pooling or direct fallback is attempted.
pub async fn Client::send_http_via_proxy(
  self : Client,
  request : Request,
  proxy~ : HttpForwardProxy,
) -> Response raise ClientError {
  self.send_forward(request, proxy~)
}

///|
/// Validated fixed-length POST metadata for the private default path.
priv struct BufferedForwardPost {
  url : Url
  content_type : String
  length : Int64
}

///|
fn buffered_forward_post(
  request : Request,
  url : Url,
) -> BufferedForwardPost raise ClientError {
  guard request.verb == "POST" &&
    !request.body.is_empty() &&
    request.body.length() <= 32768 &&
    request.headers is [(name, content_type)] &&
    @util.eq_ignore_case(name, "content-type") &&
    h2_upload_valid_content_type(content_type) else {
    raise Io(
      "HTTP proxy buffered POST requires one Content-Type and 1–32768 body bytes",
    )
  }
  { url, content_type, length: request.body.length().to_int64(), }
}

///|
/// Default send alone supplies its opted-in scoped origin or a buffered POST.
async fn Client::send_forward(
  self : Client,
  request : Request,
  proxy~ : HttpForwardProxy,
  scoped_origin? : Url,
  buffered_url? : Url,
  fallback_other_family~ : Bool = false,
) -> Response raise ClientError {
  let post = match buffered_url {
    Some(url) => Some(buffered_forward_post(request, url))
    None => None
  }
  // The response reader's method only distinguishes HEAD's body semantics.
  let read_verb : HttpForwardReadMethod = if post is Some(_) {
    Get
  } else {
    guard request.headers.is_empty() && request.body.is_empty() else {
      raise Io("HTTP proxy requests must be headerless and bodyless")
    }
    match request.verb {
      "GET" => Get
      "HEAD" => Head
      _ => raise Io("HTTP proxy requests require GET or HEAD")
    }
  }
  guard self.timeout_ms > 0 && self.max_body_bytes >= 0L else {
    raise Io("unsupported HTTP proxy exchange limits")
  }
  let mut owned : &@server.Transport? = None
  let mut dial_error : ClientError? = None
  let mut forwarded_url = ""
  defer (if owned is Some(channel) { channel.close() })
  let result = proxy.exchange_forward(
    read_verb,
    request.url,
    write=async fn(route, bytes) {
      forwarded_url = route.target
      // The bounded exchange invokes this only after validating the full head.
      let acquired = Ok(
        connect_http_forward_peer(
          route.proxy_authority,
          self.timeout_ms,
          fallback_other_family~,
        ),
      ) catch {
        err => Err(err)
      }
      let channel = match acquired {
        Ok(channel) => channel
        Err(err) => {
          // The callback API reports callback errors generically. Preserve
          // the connector's typed failure for the Client facade.
          dial_error = Some(err)
          raise err
        }
      }
      owned = Some(channel)
      if @async.is_being_cancelled() {
        @async.pause()
      }
      channel.write_all(bytes)
      if post is Some(_) {
        channel.write_all(request.body[:])
      }
    },
    read=async fn(limit) {
      match owned {
        Some(channel) => channel.read_some(max_len=limit)
        None => None
      }
    },
    max_body_bytes=self.max_body_bytes.min(2147483647L).to_int(),
    timeout_ms=self.timeout_ms,
    max_informational_heads=default_forward_informational_heads,
    allow_eof_body=false,
    allow_chunked_body=true,
    proxy_authorization?=self.proxy_auth,
    buffered_post?=post,
    origin_cookie?=scoped_origin.bind(url => self.request_cookie_header(url)),
  ) catch {
    HttpForwardExchangeError::Request(err) => raise err
    HttpForwardExchangeError::Timeout => raise Timeout
    HttpForwardExchangeError::CallbackFailed if dial_error is Some(err) =>
      raise err
    HttpForwardExchangeError::Decode(Delivery(BodyLimitExceeded(limit~, ..))) =>
      raise BodyTooLarge(limit)
    _ => raise Io("HTTP proxy exchange failed")
  }
  if result.head.status == 407 {
    raise Connect("HTTP proxy requires authentication (407)")
  }
  let headers = []
  result.head.headers.each((name, value) => {
    if scoped_origin is Some(url) && @util.eq_ignore_case(name, "set-cookie") {
      self.receive_cookie(url, value)
    }
    headers.push((name, value))
  })
  {
    status: result.head.status,
    headers,
    body: result.body,
    url: forwarded_url,
  }
}

///|
async fn connect_http_forward_peer(
  authority : String,
  timeout_ms : Int32,
  fallback_other_family~ : Bool = false,
) -> &@server.Transport raise ClientError {
  connect_http_forward_tcp(authority, timeout_ms, fallback_other_family~)
}

///|
async fn connect_http_forward_tcp(
  authority : String,
  timeout_ms : Int32,
  fallback_other_family~ : Bool = false,
) -> @server.TcpTransport raise ClientError {
  let endpoint = Url::parse("http://" + authority)
  let tcp = try {
    if endpoint.host.has_prefix("[") {
      @server.TcpTransport::connect_numeric(
        authority,
        timeout_ms~,
        default_port=80,
      )
    } else {
      @server.TcpTransport::connect_host_once(
        endpoint.host,
        port=endpoint.port.to_uint16(),
        timeout_ms~,
        fallback_other_family~,
      )
    }
  } catch {
    @server.TcpConnectError::Timeout => raise Timeout
    _ => raise Connect("cannot connect to HTTP proxy")
  }
  tcp
}
