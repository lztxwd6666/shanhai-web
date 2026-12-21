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
    let values = req.inner().headers().get_all("authorization")
    guard values is [header] && bearer_credential(header) is Some(token) else {
      return bearer_challenge()
    }
    match verify(token) {
      Accepted(name) => {
        req.extensions().set(key, name)
        next.call_or_error(req)
      }
      Rejected => bearer_challenge()
      Unavailable => @web.Response::text("service unavailable").status(503)
    }
  })
}
