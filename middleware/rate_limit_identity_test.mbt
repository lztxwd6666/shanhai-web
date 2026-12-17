///|
async test "identity rate limit refuses missing context without using a bucket" {
  guard TokenBucketStore::new(max_entries=1, capacity=1UL, interval=10UL)
    is Some(store) else {
    fail("valid rate-limit store")
  }
  let mut clock_reads = 0
  let app = @web.App::new()
    .wrap(
      rate_limit_identity(store~, key="principal", now=() => {
        clock_reads += 1
        100UL
      }),
    )
    .try_get("/report", _ => @web.Response::text("ok"))
  for
    (identity_value, status) in [
      (None, 403),
      (Some("reader"), 200),
      (Some("reader"), 429),
    ] {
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
    if identity_value is Some(name) {
      req.extensions().set("principal", name)
    }
    assert_eq(app.handle(req).inner().status().code, status)
  }
  assert_eq(clock_reads, 2)
}
