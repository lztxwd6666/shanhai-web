///|
/// The application's admission decision. A rejection may supply Retry-After
/// as a nonnegative number of seconds; None omits the header.
pub(all) enum RateLimitDecision {
  Allow
  Reject(UInt32?)
}

///|
/// Apply an application-owned rate policy once per request. This layer owns
/// no counters, clock, or client identification. Install after authentication
/// when the policy uses an authenticated request identity.
pub fn rate_limit(decide~ : (@web.Request) -> RateLimitDecision) -> @web.Layer {
  @web.Layer::new("rate_limit", (req, next) => {
    match decide(req) {
      Allow => next.call_or_error(req)
      Reject(delay) => {
        let res = @web.Response::text("too many requests").status(429)
        match delay {
          Some(seconds) => res.header("Retry-After", seconds.to_string())
          None => res
        }
      }
    }
  })
}
