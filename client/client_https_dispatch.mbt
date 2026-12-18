///|
fn Client::negotiated_eligible(
  self : Client,
  request : Request,
  url : Url,
) -> Bool {
  let jar_cookie = self.cookie_header(url.host, url.scheme).unwrap_or("")
  if url.scheme != "https" ||
    url.port < 1 ||
    url.port > 65535 ||
    self.timeout_ms <= 0 ||
    self.max_body_bytes < 0L ||
    self.max_body_bytes > 2147483647L ||
    verified_client_available(
      if self.tls_trust is CustomPemFile(_) {
        1
      } else {
        0
      },
      1,
    ) !=
    1 ||
    self.tls_trust is NoVerification ||
    self.tls_trust is CustomPemFile("") ||
    !@http.valid_field_value(jar_cookie) ||
    (
      self.connect_proxy is None &&
      self.idle.get(origin_of(url)).unwrap_or([]).length() > 0
    ) ||
    !url.path.has_prefix("/") ||
    !(url.path + url.query).iter().all(c => c >= '!' && c <= '~') ||
    (
      request.verb == "POST" &&
      (request.body.is_empty() || self.connect_proxy is Some(_))
    ) ||
    !url.host
    .iter()
    .all(c => {
      (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '.' ||
      c == '-'
    }) ||
    !url.host.iter().any(c => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
    return false
  }
  let shape = Ok(https2_request_shape(request)) catch { _ => Err(()) }
  shape is Ok(_)
}

///|
async fn Client::send_negotiated(
  self : Client,
  request : Request,
  url : Url,
  allow_idle~ : Bool = true,
) -> Response raise ClientError {
  let ca = match self.tls_trust {
    CustomPemFile(path) => path
    _ => ""
  }
  let key = (origin_of(url), ca)
  let (verb, upload, accept) = https2_request_shape(request)
  let cookie = self.cookie_header(url.host, url.scheme)
  let mut owned : HttpsClientLease? = None
  let mut used_idle = false
  let attempted_write = Ref(false)
  defer (if owned is Some(lease) { lease.close() })
  let response = @async.with_timeout(
    self.timeout_ms,
    async fn() {
      let cached = if allow_idle && self.connect_proxy is None {
        self.negotiated_idle.get(key).bind(list => list.pop())
      } else {
        None
      }
      used_idle = cached is Some(_)
      let lease = match cached {
        Some(lease) => lease
        None => {
          let raw : &@server.Transport = match self.connect_proxy {
            Some(proxy) =>
              connect_http_forward_peer(proxy.authority, self.timeout_ms)
            None =>
              @server.TcpTransport::connect_host(
                url.host,
                port=url.port.to_uint16(),
                timeout_ms=self.timeout_ms,
              ) catch {
                @server.TcpConnectError::Timeout => raise ClientError::Timeout
                _ =>
                  raise ClientError::Connect("cannot connect to HTTPS origin")
              }
          }
          let tunnel = if self.connect_proxy is Some(_) {
            Some(url)
          } else {
            None
          }
          HttpsClientLease::open(raw, url.host, ca, tunnel?) catch {
            ClientError::_ as err => raise err
            _ => raise ClientError::Connect("HTTPS TLS negotiation failed")
          }
        }
      }
      owned = Some(lease)
      if @async.is_being_cancelled() {
        @async.pause()
      }
      match lease.protocol {
        H1 => {
          let headers = @http.Headers::new()
          headers.add("Host", url.authority)
          headers.add("Accept-Encoding", "identity")
          if cookie is Some(value) {
            headers.add("Cookie", value)
          }
          if accept is Some(value) {
            headers.add("Accept", value)
          }
          if upload is Some((body, content_type)) {
            headers.add("Content-Type", content_type)
            headers.add("Content-Length", body.length().to_string())
          }
          let (result, reusable) = https_client_h1_exchange(
            verb,
            url,
            headers,
            bytes => lease.write(bytes, attempted_write~),
            limit => lease.read(limit),
            self.max_body_bytes.to_int(),
            body=request.body,
          ) catch {
            HttpForwardExchangeError::Decode(
              Delivery(BodyLimitExceeded(limit~, ..)),
            ) => raise ClientError::BodyTooLarge(limit)
            HttpForwardExchangeError::EofBodyLimit(limit) =>
              raise ClientError::BodyTooLarge(limit.to_int64())
            _ => raise ClientError::Io("HTTPS HTTP/1 exchange failed")
          }
          if @async.is_being_cancelled() {
            @async.pause()
          }
          let fields = []
          result.head.headers.each((name, value) => {
            fields.push((@util.to_lower(name), value))
          })
          if reusable &&
            self.max_idle_per_host > 0 &&
            self.connect_proxy is None {
            let list = self.negotiated_idle.get_or_init(key, () => [])
            if self.idle_count_for_origin(key.0) < self.max_idle_per_host {
              list.push(lease)
              owned = None
            }
          }
          {
            status: result.head.status,
            headers: fields,
            body: result.body,
            url: url.to_string(),
          }
        }
        H2 => {
          let over_limit = Ref(false)
          let result = http2_read_once(
            verb,
            url,
            write=bytes => lease.write(bytes),
            read=limit => lease.read(limit),
            max_body_bytes=if verb is @http.Head {
              0
            } else {
              self.max_body_bytes.to_int()
            },
            timeout_ms=self.timeout_ms,
            receive_window=h2_once_large_window,
            verified_https=true,
            accept~,
            replenish_response_credit=true,
            upload~,
            identity_encoding=true,
            stored_cookie?=cookie,
            decoded_limit_hit=over_limit,
            decode=(frames, verb, cap) => {
              @http2.Decoder::new().decode_client_buffered_response_with_trailers(
                frames,
                stream_id=1,
                verb~,
                max_frames=h2_buffered_frame_budget(cap),
                max_body_bytes=cap,
              )
            },
          ) catch {
            Http2GetOnceError::Timeout => raise ClientError::Timeout
            Http2GetOnceError::BudgetExceeded if over_limit.val =>
              raise ClientError::BodyTooLarge(self.max_body_bytes)
            _ => raise ClientError::Io("HTTPS HTTP/2 exchange failed")
          }
          let response = result.response
          {
            status: response.head.status,
            headers: response.head.fields.map(f => (f.name, f.value)),
            body: response.body,
            url: url.to_string(),
          }
        }
      }
    },
    error=ClientError::Timeout,
  ) catch {
    ClientError::Io(_) if used_idle &&
      !attempted_write.val &&
      verb != @http.Post => {
      if owned is Some(lease) {
        lease.close()
      }
      owned = None
      return self.send_negotiated(request, url, allow_idle=false)
    }
    ClientError::_ as err => raise err
    _ => raise Io("HTTPS exchange failed")
  }
  for (name, value) in response.headers {
    if @util.eq_ignore_case(name, "set-cookie") {
      self.store_cookie(url.host, value)
    }
  }
  response
}

///|
fn Client::idle_count_for_origin(self : Client, origin : String) -> Int32 {
  let mut count = self.idle.get(origin).unwrap_or([]).length()
  for key, leases in self.negotiated_idle {
    if key.0 == origin {
      count += leases.length()
    }
  }
  count
}

///|
test "IP origins and explicit unverified trust keep the legacy Client path" {
  let req = Request::new(verb="GET", url="https://catalog.example/")
  let client = Client::new()
  assert_false(
    client.negotiated_eligible(req, Url::parse("https://127.0.0.1/")),
  )
  assert_false(client.negotiated_eligible(req, Url::parse("https://[::1]/")))
  assert_false(
    client.tls_no_verify().negotiated_eligible(req, Url::parse(req.url)),
  )
}

///|
test "default POST candidate keeps existing bounded request shape" {
  let client = Client::new()
  let url = Url::parse("https://catalog.example/books")
  let request = Request::new(verb="POST", url="https://catalog.example/books").header(
    "Content-Type", "application/json",
  )
  assert_false(client.negotiated_eligible(request, url))
  let oversized = { ..request, body: Bytes::make(32769, b'x'), }
  assert_false(client.negotiated_eligible(oversized, url))
  let duplicate = request.header("content-type", "text/plain").body(b"{}")
  assert_false(client.negotiated_eligible(duplicate, url))
}

///|
async test "configured CONNECT fails unsupported requests instead of going direct" {
  let client = Client::new().https_connect_proxy(
    HttpForwardProxy::parse("http://127.0.0.1:1"),
  )
  for
    request in [
      Request::new(verb="GET", url="http://localhost/catalog"),
      Request::new(verb="POST", url="https://localhost/catalog")
      .header("Content-Type", "text/plain")
      .body(b"catalog"),
      Request::new(verb="GET", url="https://localhost/catalog").header(
        "X-Example", "catalog",
      ),
    ] {
    let result = Ok(client.send(request)) catch { err => Err(err) }
    assert_true(
      result
      is Err(
        ClientError::Io("request is outside the configured HTTPS CONNECT scope"),
      ),
    )
  }
}
