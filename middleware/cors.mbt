///|
/// CORS configuration.
///
/// Defaults are the permissive development defaults; a production service
/// should narrow `origins` and `headers`.
pub struct CorsConfig {
  /// Allowed origins, or `["*"]` for any.
  origins : Array[String]
  /// Allowed methods as text (empty means all).
  methods : Array[String]
  /// Allowed request headers (empty means all).
  headers : Array[String]
  /// Whether to allow credentials (cookies, TLS client certs).
  credentials : Bool
  /// How long a preflight result may be cached, in seconds.
  max_age : Int32
}

///|
pub fn CorsConfig::permissive() -> CorsConfig {
  {
    origins: ["*"],
    methods: [],
    headers: [],
    credentials: false,
    max_age: 86400,
  }
}

///|
pub fn CorsConfig::none() -> CorsConfig {
  { origins: [], methods: [], headers: [], credentials: false, max_age: 0, }
}

///|
/// Allow one explicit origin.
pub fn CorsConfig::allow_origin(
  self : CorsConfig,
  origin : String,
) -> CorsConfig {
  { ..self, origins: [origin], }
}

///|
/// Allow credentials (cookies, TLS client certificates).
pub fn CorsConfig::credentials(self : CorsConfig, enabled : Bool) -> CorsConfig {
  { ..self, credentials: enabled, }
}

///|
/// Build the CORS middleware.
///
/// Answer a preflight directly. Ordinary requests reach the service.
/// Every response varies by Origin, including the one served without an
/// Origin: a cache must not use that answer for a later cross-origin request.
pub fn cors(config~ : CorsConfig) -> @web.Layer {
  @web.Layer::new("cors", (req, next) => {
    let origin = req.header("origin")
    let allowed_origin = match origin {
      None => None
      Some(o) =>
        if config.origins.length() == 1 && config.origins[0] == "*" {
          // With credentials, `*` is not a valid ACAO value and reflecting an
          // arbitrary Origin would let any site read authenticated responses.
          // The wildcard therefore grants nothing until explicit origins are
          // configured.
          if config.credentials {
            None
          } else {
            Some("*")
          }
        } else {
          let mut hit = None
          for candidate in config.origins {
            if candidate == o {
              hit = Some(o)
            }
          }
          hit
        }
    }
    let preflight = req.verb() == Options &&
      origin is Some(_) &&
      req.header("access-control-request-method") is Some(_)
    let response = if preflight {
      @web.Response::new(204)
    } else {
      next.call_or_error(req)
    }
    let response = response.vary("Origin")
    guard allowed_origin is Some(allowed) else { return response }
    let response = add_cors_grant(
      response, "Access-Control-Allow-Origin", allowed,
    )
    let response = if config.credentials {
      add_cors_grant(response, "Access-Control-Allow-Credentials", "true")
    } else {
      response
    }
    if preflight {
      response
      .header("Access-Control-Allow-Methods", methods_text(config))
      .header("Access-Control-Allow-Headers", headers_text(config))
      .header("Access-Control-Max-Age", config.max_age.to_string())
    } else {
      response.header("Access-Control-Expose-Headers", "*")
    }
  })
}

///|
/// The Fetch grammar allows just one origin and one exact credential grant.
/// Do not duplicate an agreed grant, or turn conflicting fields into a grant.
fn add_cors_grant(
  response : @web.Response,
  name : String,
  value : String,
) -> @web.Response {
  if response.inner().headers().get_all(name) is [existing] && existing == value {
    response
  } else {
    response.header(name, value)
  }
}

///|
fn methods_text(config : CorsConfig) -> String {
  if config.methods.length() == 0 {
    "GET, POST, PUT, DELETE, PATCH, OPTIONS, HEAD".to_string()
  } else {
    config.methods.join(", ")
  }
}

///|
fn headers_text(config : CorsConfig) -> String {
  if config.headers.length() == 0 {
    "*".to_string()
  } else {
    config.headers.join(", ")
  }
}

///|
async test "cors preflight" {
  let layer = cors(config=CorsConfig::permissive())
  let h = @http.Headers::new()
  h.add("Origin", "https://example.com")
  h.add("Access-Control-Request-Method", "POST")
  let inner = @http.Request::new(
    verb=Options,
    target="/api",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = @web.Request::new(inner, [])
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 204)
  assert_eq(res.inner().headers().get("access-control-allow-origin"), Some("*"))
}

///|
async test "cors simple request gets allow-origin" {
  let layer = cors(config=CorsConfig::permissive())
  let h = @http.Headers::new()
  h.add("Origin", "https://example.com")
  let inner = @http.Request::new(
    verb=Get,
    target="/api",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = @web.Request::new(inner, [])
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().headers().get("access-control-allow-origin"), Some("*"))
}
