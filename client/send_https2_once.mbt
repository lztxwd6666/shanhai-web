///|
/// Send one verified HTTPS HTTP/2 request directly to its URL origin.
/// Resolve the hostname once and try the first OS-selected address only.
/// The URL hostname still supplies SNI, certificate verification and authority.
/// GET, HEAD and POST use the same request limits as send_https2_once.
/// Client::timeout_ms covers resolution, connect, TLS and the exchange.
/// No redirects, cookies, proxy, retries or HTTP/1.1 fallback are attempted.
pub async fn Client::send_https2(
  self : Client,
  request : Request,
) -> Response raise ClientError {
  let (response, _) = self.send_https2_selected(request, None, false)
  response
}

///|
/// Send a bodyless GET or HEAD, or a bounded POST with Content-Type, over
/// verified TLS with exact h2 ALPN. Each method permits one optional Accept. HEAD returns no body
/// and retains response headers such as the representation's Content-Length.
/// `peer` is an explicitly chosen numeric TCP endpoint; SNI and certificate
/// checks use the DNS name in the HTTPS URL, not the numeric peer.
/// Honors this Client's TLS roots, deadline and response cap (at most 1 MiB).
/// A nonempty cookie jar is rejected. There is no redirect, cookie processing,
/// pooling, fallback or retry. When http_connect=true, peer is an explicit
/// HTTP/1 proxy endpoint with a required port; Client::proxy_auth supplies
/// optional Proxy-Authorization only for the CONNECT request.
/// The connection is always closed. The normal Client::send is unchanged.
pub async fn Client::send_https2_once(
  self : Client,
  request : Request,
  peer~ : String,
  http_connect~ : Bool = false,
) -> Response raise ClientError {
  let (response, _) = self.send_https2_selected(
    request,
    Some(peer),
    http_connect,
  )
  response
}

///|
async fn Client::send_https2_selected(
  self : Client,
  request : Request,
  peer : String?,
  http_connect : Bool,
) -> (Response, String) raise ClientError {
  let origin = Url::parse(request.url)
  guard origin.scheme == "https" &&
    origin.host
    .iter()
    .any(c => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) &&
    origin.host
    .iter()
    .all(c => {
      c == '.' ||
      c == '-' ||
      (c >= '0' && c <= '9') ||
      (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z')
    }) else {
    raise BadUrl("HTTPS HTTP/2 requires a DNS origin")
  }
  guard origin.port >= 1 && origin.port <= 65535 else {
    raise BadUrl("HTTPS HTTP/2 requires a port between 1 and 65535")
  }
  guard self.timeout_ms > 0 && self.max_body_bytes >= 0L else {
    raise Io("unsupported one-shot HTTPS HTTP/2 limits")
  }
  let (verb, upload, accept) = https2_request_shape(request)
  guard self.cookies.is_empty() else {
    raise Io("one-shot HTTPS HTTP/2 does not send stored cookies")
  }
  let ca_file = match self.tls_trust {
    SystemRoot => ""
    CustomPemFile(path) if !path.is_empty() => path
    _ => raise Connect("HTTPS HTTP/2 requires verified TLS trust")
  }
  let (result, endpoint) = @async.with_timeout(
    self.timeout_ms,
    () => {
      https2_send_to_peer(
        origin,
        verb,
        upload,
        accept,
        peer,
        http_connect,
        ca_file,
        self.timeout_ms,
        self.max_body_bytes,
        proxy_authorization?=self.proxy_auth,
      )
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::_ as error => raise error
    _ => raise Io("HTTPS HTTP/2 exchange failed")
  }
  (
    {
      status: result.head.status,
      headers: result.head.fields.map(f => (f.name, f.value)),
      body: result.body,
      url: origin.to_string(),
    },
    endpoint,
  )
}

///|
async fn https2_send_to_peer(
  origin : Url,
  verb : @http.Method,
  upload : (Bytes, String)?,
  accept : String?,
  peer : String?,
  http_connect : Bool,
  ca_file : String,
  timeout_ms : Int32,
  max_body_bytes : Int64,
  proxy_authorization? : String,
) -> (@http2.ClientBufferedResponse, String) raise ClientError {
  let tcp = try {
    match peer {
      Some(endpoint) =>
        @server.TcpTransport::connect_numeric(
          endpoint,
          timeout_ms~,
          default_port=if http_connect { 0 } else { origin.port.to_uint16() },
        )
      None =>
        @server.TcpTransport::connect_host_once(
          origin.host,
          port=origin.port.to_uint16(),
          timeout_ms~,
        )
    }
  } catch {
    @server.TcpConnectError::Timeout => raise Timeout
    _ => raise Connect("cannot connect to HTTPS HTTP/2 peer")
  }
  let channel : &@server.Transport = tcp
  defer channel.close()
  let mut prefix = if http_connect {
    establish_https2_tunnel(origin, channel, proxy_authorization?)
  } else {
    b""[:]
  }
  let endpoint = match peer {
    Some(endpoint) => endpoint
    None =>
      match channel.peer_addr() {
        Some(endpoint) => endpoint
        None =>
          raise Connect("HTTPS HTTP/2 could not identify the connected peer")
      }
  }
  let result = verified_h2_send_over_wire(
    origin,
    verb,
    upload,
    accept,
    ca_file,
    write_wire=bytes => channel.write_all(bytes),
    read_wire=max_len => {
      if prefix.is_empty() {
        channel.read_some(max_len~)
      } else {
        let size = prefix.length().min(max_len)
        let chunk = prefix[:size].to_owned()
        prefix = prefix[size:]
        Some(chunk)
      }
    },
    max_body_bytes=if verb is @http.Head {
      0
    } else {
      max_body_bytes.min(1048576L).to_int()
    },
    timeout_ms~,
  ) catch {
    Http2GetOnceError::Timeout => raise Timeout
    Http2GetOnceError::InvalidOrigin =>
      raise Connect("HTTPS HTTP/2 TLS verification failed")
    _ => raise Io("HTTPS HTTP/2 exchange failed")
  }
  (result, endpoint)
}

///|
fn https2_request_shape(
  request : Request,
) -> (@http.Method, (Bytes, String)?, String?) raise ClientError {
  if (request.verb == "GET" || request.verb == "HEAD") &&
    request.body.is_empty() {
    let verb = if request.verb == "GET" { @http.Get } else { @http.Head }
    if request.headers.is_empty() {
      return (verb, None, None)
    }
    guard request.headers is [(name, value)] &&
      @util.eq_ignore_case(name, "accept") &&
      https2_valid_accept(value) else {
      raise Io("HTTPS HTTP/2 GET and HEAD accept only one bounded Accept field")
    }
    return (verb, None, Some(value))
  }
  guard request.verb == "POST" &&
    request.headers.length() <= 2 &&
    request.body.length() <= 32768 else {
    raise Io("unsupported one-shot HTTPS HTTP/2 request")
  }
  let mut content_type = None
  let mut accept = None
  for (name, value) in request.headers {
    if @util.eq_ignore_case(name, "content-type") &&
      content_type is None &&
      !value.is_empty() &&
      value.length() <= 256 &&
      @http.valid_field_value(value) &&
      @http.trim_field_ows(value).length() == value.length() {
      content_type = Some(value)
    } else if @util.eq_ignore_case(name, "accept") &&
      accept is None &&
      https2_valid_accept(value) {
      accept = Some(value)
    } else {
      raise Io(
        "HTTPS HTTP/2 POST requires Content-Type and allows one optional Accept",
      )
    }
  }
  guard content_type is Some(value) else {
    raise Io("HTTPS HTTP/2 POST requires one valid Content-Type")
  }
  (Post, Some((request.body, value)), accept)
}

///|
fn https2_valid_accept(value : String) -> Bool {
  !value.is_empty() &&
  value.length() <= 256 &&
  value.iter().all(c => c >= ' ' && c <= '~') &&
  @http.trim_field_ows(value).length() == value.length()
}
