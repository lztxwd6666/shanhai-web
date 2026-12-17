///|
/// Application authorization result. Unavailable means the policy could not
/// make a decision; it is not permission to continue.
pub(all) enum IdentityAuthorization {
  Allow
  Deny
  Unavailable
}

///|
/// Authorize an identity from earlier authentication using an async policy.
/// Missing identity and policy denial return 403; unavailable policy returns
/// a generic 503. Only Allow reaches the handler. Authentication remains
/// responsible for challenges; policy errors use normal app error handling.
pub fn authorize_identity_async(
  decide~ : async (String) -> IdentityAuthorization,
  key~ : String = "identity",
) -> @web.Layer {
  @web.Layer::new("authorize_identity_async", (req, next) => {
    guard identity(req, key~) is Some(name) else {
      return @web.Response::text("forbidden").status(403)
    }
    match decide(name) {
      Allow => next.call_or_error(req)
      Deny => @web.Response::text("forbidden").status(403)
      Unavailable => @web.Response::text("service unavailable").status(503)
    }
  })
}
