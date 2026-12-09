///|
/// CSRF protection by double-submit token.
///
/// The token is a random value stored in a cookie and echoed by the page in a
/// header (or a form field). A cross-site request cannot read the cookie, so it
/// cannot produce a matching pair. This is stateless, which is why it is the
/// default: it needs no server-side storage and survives a restart.
///
/// Safe methods are exempt; everything else must present a matching token.
pub struct CsrfConfig {
  /// Cookie name.
  cookie : String
  /// Header the client echoes the token in.
  ///
  /// A header, not a form field: a form field would require reading the body
  /// before the check, and a modern client can always set a header.
  header : String
  /// `SameSite` policy for the cookie.
  same_site : String
  /// Send the cookie only over TLS.
  secure : Bool
}

///|
pub fn CsrfConfig::default() -> CsrfConfig {
  {
    cookie: "shanhai.csrf",
    header: "X-CSRF-Token",
    same_site: "Strict",
    secure: true,
  }
}

///|
/// Whether a method changes state and therefore needs the token.
fn needs_token(verb : @http.Method) -> Bool {
  match verb {
    @http.Get | @http.Head | @http.Options | @http.Trace => false
    _ => true
  }
}

///|
/// The CSRF middleware.
///
/// It issues a token on a safe request when the client has none, and verifies
/// the pair on an unsafe one. A rejection is `403` with no detail: telling a
/// caller *why* the token failed helps an attacker.
pub fn csrf(config~ : CsrfConfig = CsrfConfig::default()) -> @web.Layer {
  @web.Layer::new("csrf", (req, next) => {
    let existing = @http.parse_request(req.header("cookie").unwrap_or(""))
    // Match the session middleware: the first occurrence of a name wins. The
    // two used to disagree (session took the first, this took the last), so a
    // client that sent two same-named cookies — an old and a new value, or an
    // injected one — had the two security components read different values.
    let mut current : String? = None
    let mut seen = false
    for pair in existing {
      let (k, v) = pair
      if k == config.cookie && !seen {
        current = Some(v)
        seen = true
      }
    }
    if needs_token(req.verb()) {
      let presented = match req.header(config.header) {
        Some(v) if v.length() > 0 => Some(v)
        _ => None
      }
      let ok = match (current, presented) {
        (Some(expected), Some(given)) =>
          @util.constant_time_eq(@utf8.encode(expected), @utf8.encode(given))
        _ => false
      }
      if !ok {
        return @web.Response::text("csrf check failed").status(403)
      }
      return next.call_or_error(req)
    }
    // A safe request: make sure the client has a token to echo later.
    let response = next.call_or_error(req)
    match current {
      Some(_) => response
      None =>
        match @util.random_token(32) {
          Some(token) =>
            response.set_cookie(
              @http.Cookie::{
                name: config.cookie,
                value: token,
                path: Some("/"),
                domain: None,
                expires: None,
                max_age: None,
                secure: config.secure,
                http_only: false,
                same_site: Some(config.same_site),
              }.to_set_cookie(),
            )
          None => response
        }
    }
  })
}

///|
async test "a safe request issues a token" {
  let layer = csrf()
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
  assert_eq(res.cookies().length(), 1)
  assert_true(res.cookies()[0].has_prefix("shanhai.csrf="))
}

///|
async test "an unsafe request without a token is 403" {
  let layer = csrf()
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 403)
}

///|
async test "a matching token pair passes" {
  let layer = csrf()
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.csrf=abc123")
  h.add("X-CSRF-Token", "abc123")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  assert_eq((layer.func)(req, next).inner().status().code, 200)
}

///|
async test "a mismatched token pair is 403" {
  let layer = csrf()
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.csrf=abc123")
  h.add("X-CSRF-Token", "evil")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  assert_eq((layer.func)(req, next).inner().status().code, 403)
}
