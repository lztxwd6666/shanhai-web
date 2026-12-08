///|
/// The WebSocket opening handshake (RFC 6455 §4).
///
/// Shanhai computes the accept key itself: `base64(SHA1(client_key + GUID))`.
/// The GUID is a protocol constant, not a secret; the security comes from the
/// client key being random.
const WS_GUID : String = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

///|
/// Compute the `Sec-WebSocket-Accept` value for a client key.
pub fn accept_key(client_key : StringView) -> String {
  let combined = @utf8.encode(client_key.to_owned() + WS_GUID)
  let digest = @util.sha1(combined)
  @base64.encode(digest, padding=true)
}

///|
/// Why an upgrade request was refused.
#derive(Debug, Eq)
pub(all) suberror UpgradeError {
  /// The request was not a `GET`.
  NotGet
  /// The `Upgrade` header did not include `websocket`.
  BadUpgrade
  /// `Connection` did not list `upgrade`.
  BadConnection
  /// The version was not 13.
  BadVersion(String)
  /// The key was missing.
  MissingKey
  /// The key was not 16 base64-encoded bytes.
  BadKey(String)
}

///|
/// Whether the request's `Origin` is one the application allows.
///
/// Browsers send `Origin` on a WebSocket handshake; a page on another site can
/// otherwise open an authenticated socket against a same-site cookie, which is
/// cross-site WebSocket hijacking. Non-browser clients omit `Origin`, so
/// `allow_absent` decides whether they are accepted.
pub fn origin_allowed(
  req : @web.Request,
  allowed : Array[String],
  allow_absent~ : Bool = false,
) -> Bool {
  match req.header("origin") {
    None => allow_absent
    Some(origin) => {
      for a in allowed {
        if @util.eq_ignore_case(a, origin) {
          return true
        }
      }
      false
    }
  }
}

///|
/// Validate an upgrade request and return the key.
pub fn validate(req : @web.Request) -> String raise UpgradeError {
  if req.verb() != Get {
    raise NotGet
  }
  let upgrade = match req.header("upgrade") {
    Some(v) => v
    None => raise BadUpgrade
  }
  let mut has_websocket = false
  for token in @http.split_list(upgrade) {
    if @util.eq_ignore_case(token, "websocket") {
      has_websocket = true
    }
  }
  if !has_websocket {
    raise BadUpgrade
  }
  let connection = match req.header("connection") {
    Some(v) => v
    None => raise BadConnection
  }
  let mut has_upgrade = false
  for token in @http.split_list(connection) {
    if @util.eq_ignore_case(token, "upgrade") {
      has_upgrade = true
    }
  }
  if !has_upgrade {
    raise BadConnection
  }
  match req.header("sec-websocket-version") {
    Some(v) => if v != "13" { raise BadVersion(v) }
    None => raise BadVersion("")
  }
  let key = match req.header("sec-websocket-key") {
    Some(v) => v
    None => raise MissingKey
  }
  // Must decode to 16 bytes.
  let decoded = @base64.decode(key) catch { _ => raise BadKey(key) }
  if decoded.length() != 16 {
    raise BadKey(key)
  }
  key
}

///|
/// The 101 response that completes the handshake.
///
/// When `deflate` is given, the response accepts `permessage-deflate` and the
/// caller must construct the `Conn` with the matching compression setting.
pub fn upgrade_response(
  req : @web.Request,
  key : String,
  deflate? : PerMessageDeflate,
) -> @web.Response {
  let response = @web.Response::new(101)
    .header("Upgrade", "websocket")
    .header("Connection", "Upgrade")
    .header("Sec-WebSocket-Accept", accept_key(key))
  let response = match deflate {
    Some(config) =>
      response.header("Sec-WebSocket-Extensions", accept_header(config))
    None => response
  }
  match req.header("sec-websocket-protocol") {
    Some(proto) =>
      // Echo the first offered subprotocol only if the application asked for it;
      // the framework does not choose, so this is left to the caller. Here we
      // simply do not echo, which is valid.
      ignore(proto)
    None => ()
  }
  response
}

///|
test "accept key rfc example" {
  // RFC 6455 §1.3 example.
  assert_eq(
    accept_key("dGhlIHNhbXBsZSBub25jZQ=="),
    "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=",
  )
}

///|
fn upgrade_req(headers : @http.Headers, verb : @http.Method) -> @web.Request {
  let inner = @http.Request::new(
    verb~,
    target="/chat",
    version=Http11,
    headers~,
    body=b"",
  )
  @web.Request::new(inner, [])
}

///|
test "validate good upgrade" {
  let h = @http.Headers::new()
  h.add("Upgrade", "websocket")
  h.add("Connection", "keep-alive, Upgrade")
  h.add("Sec-WebSocket-Version", "13")
  h.add("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
  let req = upgrade_req(h, Get)
  let key = validate(req) catch { _ => fail("expected valid upgrade") }
  assert_eq(key, "dGhlIHNhbXBsZSBub25jZQ==")
  let res = upgrade_response(req, key)
  assert_eq(res.inner().status().code, 101)
  assert_eq(
    res.inner().headers().get("sec-websocket-accept"),
    Some("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="),
  )
}

///|
test "validate rejects wrong method" {
  let h = @http.Headers::new()
  h.add("Upgrade", "websocket")
  h.add("Connection", "Upgrade")
  h.add("Sec-WebSocket-Version", "13")
  h.add("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
  let req = upgrade_req(h, Post)
  let r = Ok(validate(req)) catch {
    UpgradeError::NotGet => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "validate rejects bad version" {
  let h = @http.Headers::new()
  h.add("Upgrade", "websocket")
  h.add("Connection", "Upgrade")
  h.add("Sec-WebSocket-Version", "8")
  h.add("Sec-WebSocket-Key", "dGhlIHNhbXBsZSBub25jZQ==")
  let req = upgrade_req(h, Get)
  let r = Ok(validate(req)) catch {
    UpgradeError::BadVersion(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "validate rejects short key" {
  let h = @http.Headers::new()
  h.add("Upgrade", "websocket")
  h.add("Connection", "Upgrade")
  h.add("Sec-WebSocket-Version", "13")
  h.add("Sec-WebSocket-Key", "c2hvcnQ=")
  let req = upgrade_req(h, Get)
  let r = Ok(validate(req)) catch {
    UpgradeError::BadKey(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}
