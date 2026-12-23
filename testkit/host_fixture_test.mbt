///|
fn host_fixture_app(name : String, status : Int32) -> @web.App {
  let tenant = @web.Layer::new("catalog-tenant", async fn(req, next) {
    next.call(req).header("X-Catalog-Tenant", name)
  })
  @web.App::new()
  .try_get("/catalog", _ => @web.Response::text(name).status(status))
  .wrap(tenant)
}

///|
async test "host fixture dispatches through wildcard exact and default middleware" {
  let router = @web.HostRouter::new(host_fixture_app("default", 200))
    .with_wildcard_host("*.catalog.localhost", host_fixture_app("catalog", 202))
    .with_host("staff.catalog.localhost", host_fixture_app("staff", 203))
  let base = @testkit.TestRequest::new(@http.Get, "/catalog")
  for
    (host, name, status) in [
      ("books.catalog.localhost", "catalog", 202),
      ("staff.catalog.localhost", "staff", 203),
      ("localhost", "default", 200),
    ] {
    let result = base
      .with_header("Host", host)
      .send_host(router, timeout_ms=1000, max_response_bytes=32)
    assert_eq(result.status(), status)
    assert_eq(result.text(), name)
    assert_eq(result.header("x-catalog-tenant"), Some(name))
  }
}
