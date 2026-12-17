///|
async test "application composes an endpoint bucket and Retry-After" {
  guard TokenBucket::new(capacity=1UL, interval=10UL, now=100UL) is Some(start) else {
    fail("valid bucket")
  }
  let mut clock_seconds = 100UL
  let mut bucket = start
  let mut handled = 0
  let app = @web.App::new()
    .wrap(
      rate_limit(decide=_ => {
        let (next, admitted) = bucket.take(now=clock_seconds)
        bucket = next
        if admitted {
          Allow
        } else {
          let delay = match next.next_admissible_tick(now=clock_seconds) {
            Some(tick) if tick - clock_seconds <= 4294967295UL =>
              Some((tick - clock_seconds).to_uint())
            _ => None
          }
          Reject(delay)
        }
      }),
    )
    .try_get("/report", _ => {
      handled += 1
      @web.Response::text("ok")
    })
  for
    (tick, status, delay) in [
      (100UL, 200, None),
      (103UL, 429, Some("7")),
      (109UL, 429, Some("1")),
      (110UL, 200, None),
    ] {
    clock_seconds = tick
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
    assert_eq(response.headers().get("Retry-After"), delay)
  }
  assert_eq(handled, 2)
}
