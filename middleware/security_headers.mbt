///|
/// Security headers a browser needs before it will run anything safely.
///
/// The defaults are the strict ones; a deployment widens them deliberately.
/// Every value here is a header a browser enforces, not a suggestion, which is
/// why they ship on by default rather than as an opt-in.
#derive(Eq, Debug)
pub(all) struct SecurityHeaders {
  /// `Content-Security-Policy`. Empty disables it.
  csp : String
  /// `Strict-Transport-Security`. Empty disables it (correct for plain HTTP).
  hsts : String
  /// `X-Content-Type-Options`.
  no_sniff : Bool
  /// `X-Frame-Options`.
  frame_options : String
  /// `Referrer-Policy`.
  referrer_policy : String
  /// `Permissions-Policy`.
  permissions_policy : String
}

///|
/// The defaults: a self-only CSP, no framing, no MIME sniffing, a conservative
/// referrer policy, and camera/microphone/geolocation denied.
pub fn SecurityHeaders::default() -> SecurityHeaders {
  {
    csp: "default-src 'self'; frame-ancestors 'none'; base-uri 'self'; object-src 'none'",
    hsts: "max-age=31536000; includeSubDomains",
    no_sniff: true,
    frame_options: "DENY",
    referrer_policy: "strict-origin-when-cross-origin",
    permissions_policy: "camera=(), microphone=(), geolocation=()",
  }
}

///|
/// Defaults without HSTS, for a service behind a TLS-terminating proxy or on
/// plain HTTP: HSTS over HTTP is ignored by browsers and misleads a reader.
pub fn SecurityHeaders::plaintext() -> SecurityHeaders {
  { ..SecurityHeaders::default(), hsts: "", }
}

///|
/// Apply the headers to every dispatched response. Pre-dispatch early errors
/// (400/408/413/417/431) are written by the server before middleware and do
/// not carry these headers; CORS and logger layers also do not see them.
pub fn security_headers(
  config~ : SecurityHeaders = SecurityHeaders::default(),
) -> @web.Layer {
  @web.Layer::new("security-headers", (req, next) => {
    let response = next.call_or_error(req)
    let response = if config.csp.length() > 0 {
      response.header("Content-Security-Policy", config.csp)
    } else {
      response
    }
    let response = if config.hsts.length() > 0 {
      response.header("Strict-Transport-Security", config.hsts)
    } else {
      response
    }
    let response = if config.no_sniff {
      response.header("X-Content-Type-Options", "nosniff")
    } else {
      response
    }
    let response = if config.frame_options.length() > 0 {
      response.header("X-Frame-Options", config.frame_options)
    } else {
      response
    }
    let response = if config.referrer_policy.length() > 0 {
      response.header("Referrer-Policy", config.referrer_policy)
    } else {
      response
    }
    if config.permissions_policy.length() > 0 {
      response.header("Permissions-Policy", config.permissions_policy)
    } else {
      response
    }
  })
}

///|
async test "security headers are applied" {
  let layer = security_headers()
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  let headers = res.inner().headers()
  assert_eq(headers.get("x-content-type-options"), Some("nosniff"))
  assert_eq(headers.get("x-frame-options"), Some("DENY"))
  assert_true(headers.get("content-security-policy") is Some(_))
  assert_true(headers.get("strict-transport-security") is Some(_))
}

///|
async test "plaintext omits HSTS" {
  let layer = security_headers(config=SecurityHeaders::plaintext())
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().headers().get("strict-transport-security"), None)
}
