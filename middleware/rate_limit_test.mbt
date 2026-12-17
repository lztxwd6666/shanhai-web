///|
async test "application rate policy decides once and controls admission" {
  let fixtures : Array[(RateLimitDecision, Int32, String?)] = [
    (Allow, 200, None),
    (Reject(Some(12U)), 429, Some("12")),
    (Reject(Some(0U)), 429, Some("0")),
    (Reject(None), 429, None),
  ]
  for (decision, status, retry_after) in fixtures {
    let mut decisions = 0
    let mut handled = 0
    let app = @web.App::new()
      .wrap(
        rate_limit(decide=_ => {
          decisions += 1
          decision
        }),
      )
      .try_get("/report", _ => {
        handled += 1
        @web.Response::text("ok")
      })
    let req = @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target="/report",
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status)
    assert_eq(response.headers().get("Retry-After"), retry_after)
    assert_eq(decisions, 1)
    assert_eq(handled, if status == 200 { 1 } else { 0 })
  }
}
