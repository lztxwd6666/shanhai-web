///|
async test "checked host configuration works on an ordinary route group" {
  guard HostGuard::new("Reports.Example.:8443") is Some(guarded_host) else {
    fail("valid configured host")
  }
  assert_eq(guarded_host.host, "reports.example")
  assert_true(HostGuard::new("") is None)
  let app = App::new()
    .group("/reports", guards=[guarded_host])
    .try_get("/today", _ => Response::text("reports"))
    .done()
  for
    (host, status) in [
      ("reports.example", 200),
      ("REPORTS.EXAMPLE:9443", 200),
      ("assets.example", 404),
    ] {
    let headers = @http.Headers::new()
    headers.add("Host", host)
    let req = Request::new(
      @http.Request::new(
        verb=Get,
        target="/reports/today",
        version=Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    assert_eq(app.handle(req).inner().status().code, status)
  }
}
