///|
/// Bearer-token authentication.
///
/// Shanhai verifies the token and puts a name in the request extensions; it does
/// not decide what that name may do. Authorization is a policy the application
/// owns, because the shape of "who can do what" is the application's data model.
///
/// The token check is a constant-time comparison against a configured value or
/// against a verifier callback, whichever the deployment has.
pub struct BearerConfig {
  /// The accepted token, or `None` when `verify` decides.
  token : String?
  /// A verifier for tokens minted elsewhere (a database, a JWT issuer).
  verify : ((String) -> String?)?
  /// Extension key the authenticated name is stored under.
  identity_key : String
  /// Whether a missing or invalid token is a 401.
  required : Bool
}

///|
/// A single fixed token.
pub fn BearerConfig::fixed(token~ : String) -> BearerConfig {
  {
    token: Some(token),
    verify: None,
    identity_key: "identity",
    required: true,
  }
}

///|
/// Delegate verification to a callback that returns the identity.
pub fn BearerConfig::custom(verify~ : (String) -> String?) -> BearerConfig {
  {
    token: None,
    verify: Some(verify),
    identity_key: "identity",
    required: true,
  }
}

///|
/// Read the authenticated identity from the request extensions.
pub fn identity(req : @web.Request, key~ : String = "identity") -> String? {
  req.extensions().get(key)
}

///|
/// Apply an application policy to the request-local authenticated identity.
/// Missing and denied identities both get 403. Install after authentication;
/// the authenticator is responsible for 401 responses and challenges.
pub fn authorize_identity(
  allow~ : (String) -> Bool,
  key~ : String = "identity",
) -> @web.Layer {
  @web.Layer::new("authorize_identity", (req, next) => {
    match identity(req, key~) {
      Some(name) if allow(name) => next.call_or_error(req)
      _ => @web.Response::text("forbidden").status(403)
    }
  })
}

///|
/// The bearer-token middleware.
pub fn bearer(config~ : BearerConfig) -> @web.Layer {
  @web.Layer::new("bearer", (req, next) => {
    let values = req.inner().headers().get_all("authorization")
    let header = match values {
      [] =>
        if config.required {
          return bearer_challenge()
        } else {
          return next.call_or_error(req)
        }
      [value] => value
      _ => return bearer_challenge()
    }
    guard bearer_credential(header) is Some(token) else {
      return bearer_challenge()
    }
    let identity = match (config.verify, config.token) {
      (Some(verify), _) => verify(token)
      (None, Some(expected)) =>
        if @util.constant_time_eq(@utf8.encode(token), @utf8.encode(expected)) {
          Some("token")
        } else {
          None
        }
      (None, None) => None
    }
    match identity {
      Some(name) => {
        req.extensions().set(config.identity_key, name)
        next.call_or_error(req)
      }
      None =>
        @web.Response::text("unauthorized")
        .status(401)
        .header("WWW-Authenticate", "Bearer")
    }
  })
}

///|
fn bearer_credential(header : String) -> String? {
  guard header.length() > 7 && @util.to_lower(header[:7]) == "bearer " else {
    return None
  }
  let token = @http.trim_field_ows(header[7:])
  if token.is_empty() {
    None
  } else {
    Some(token.to_owned())
  }
}

///|
fn bearer_challenge() -> @web.Response {
  @web.Response::text("unauthorized")
  .status(401)
  .header("WWW-Authenticate", "Bearer")
}

///|
async test "a valid token reaches the handler with an identity" {
  let layer = bearer(config=BearerConfig::fixed(token="s3cret"))
  let h = @http.Headers::new()
  h.add("Authorization", "Bearer s3cret")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 200)
  assert_eq(req.extensions().get("identity"), Some("token"))
}

///|
async test "a missing token is 401" {
  let layer = bearer(config=BearerConfig::fixed(token="s3cret"))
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
  assert_eq((layer.func)(req, next).inner().status().code, 401)
}

///|
async test "a wrong token is 401" {
  let layer = bearer(config=BearerConfig::fixed(token="s3cret"))
  let h = @http.Headers::new()
  h.add("Authorization", "Bearer wrong")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  assert_eq((layer.func)(req, next).inner().status().code, 401)
}

///|
async test "a custom verifier maps the token to a name" {
  let layer = bearer(
    config=BearerConfig::custom(verify=fn(t) {
      if t == "abc" {
        Some("ada")
      } else {
        None
      }
    }),
  )
  let h = @http.Headers::new()
  h.add("Authorization", "Bearer abc")
  let req = @web.Request::new(
    @http.Request::new(
      verb=@http.Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let next = @web.Service::new("ok", _ => @web.Response::text("ok"))
  ignore((layer.func)(req, next))
  assert_eq(req.extensions().get("identity"), Some("ada"))
}
