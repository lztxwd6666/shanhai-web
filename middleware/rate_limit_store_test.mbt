///|
async test "store middleware separates quota rejection from entry capacity" {
  guard TokenBucketStore::new(max_entries=1, capacity=1UL, interval=10UL)
    is Some(store) else {
    fail("valid rate-limit store")
  }
  let mut clock = 100UL
  let mut key_reads = 0
  let mut clock_reads = 0
  let mut handled = 0
  let app = @web.App::new()
    .wrap(
      rate_limit_store(
        store~,
        key=req => {
          key_reads += 1
          req.extensions().get("fixture-key").unwrap_or("fixture-default")
        },
        now=() => {
          clock_reads += 1
          clock
        },
      ),
    )
    .try_get("/report", _ => {
      handled += 1
      @web.Response::text("ok")
    })
  for
    (key, tick, status) in [
      ("north", 100UL, 200),
      ("north", 101UL, 429),
      ("south", 102UL, 503),
      ("north", 110UL, 200),
    ] {
    clock = tick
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
    req.extensions().set("fixture-key", key)
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status)
    assert_eq(response.headers().get("Retry-After"), None)
  }
  assert_eq(key_reads, 4)
  assert_eq(clock_reads, 4)
  assert_eq(handled, 2)
}
