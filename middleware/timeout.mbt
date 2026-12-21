///|
/// Cooperative per-handler timeout middleware.
///
/// The deadline covers the inner middleware and handler until they return a
/// `Response`. It does **not** cover a streaming body produced after the
/// handler returns; wrap the producer if the body itself needs a deadline.
///
/// A handler cancelled by the deadline may still clean up through
/// `@async.handle_cancellation`; if it returns after the deadline, the timeout
/// response replaces its late value so the deadline always wins.
///
/// `ms` must be positive and `status` an error status (400–599). Invalid
/// configuration returns `None` rather than registering a layer that cannot
/// behave as documented.
pub fn timeout(ms : Int32, status~ : Int32 = 504) -> @web.Layer? {
  if ms <= 0 || status < 400 || status > 599 {
    return None
  }
  Some(
    @web.Layer::new("timeout", (req, next) => {
      let cancelled = [false]
      let outcome = @async.with_timeout_opt(ms, async fn() {
        let response = next.call_or_error(req)
        if @async.is_being_cancelled() {
          cancelled[0] = true
        }
        response
      })
      match outcome {
        Some(response) =>
          if cancelled[0] {
            @web.Response::text("request timed out").status(status)
          } else {
            response
          }
        None => @web.Response::text("request timed out").status(status)
      }
    }),
  )
}
