///|
/// Application verifier outcome. Only an accepted identity is stored on the
/// request. Unavailable means the verifier could not make a decision.
pub(all) enum BearerVerification {
  Accepted(String)
  Rejected
  Unavailable
}

///|
/// Require a bearer credential and delegate verification to the application's
/// async callback. Rejected credentials get 401 and a Bearer challenge;
/// unavailable verification gets a generic 503 and no identity. This layer
/// does not copy the token to extensions or log it. The verifier owns timeouts
/// and backend policy; errors it raises use normal application error handling.
pub fn bearer_async(
  verify~ : async (String) -> BearerVerification,
  key~ : String = "identity",
) -> @web.Layer {
  @web.Layer::new("bearer_async", (req, next) => {
    guard req.header("authorization") is Some(header) &&
      header.length() > 7 &&
      @util.to_lower(header[:7]) == "bearer " else {
      return bearer_async_challenge()
    }
    let token = @http.trim_field_ows(header[7:])
    guard !token.is_empty() else { return bearer_async_challenge() }
    match verify(token.to_owned()) {
      Accepted(name) => {
        req.extensions().set(key, name)
        next.call_or_error(req)
      }
      Rejected => bearer_async_challenge()
      Unavailable => @web.Response::text("service unavailable").status(503)
    }
  })
}

///|
fn bearer_async_challenge() -> @web.Response {
  @web.Response::text("unauthorized")
  .status(401)
  .header("WWW-Authenticate", "Bearer")
}
