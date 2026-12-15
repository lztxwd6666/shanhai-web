///|
async test "README mounts request metrics and a scrape route" {
  let app = @web.App::new().try_get("/", _ => @web.Response::text("hello"))
  let registry = @observe.Registry::new()
  let app = app
    .wrap(@observe.metrics(registry))
    .try_get("/metrics", _ => @web.Response::text(registry.render_prometheus()))
  let response = @testkit.TestRequest::new(@http.Get, "/").send(app)
  assert_eq(response.status(), 200)
  let scrape = @testkit.TestRequest::new(@http.Get, "/metrics").send(app)
  assert_eq(scrape.status(), 200)
  assert_true(
    scrape
    .text()
    .contains("shanhai_requests_total{method=\"GET\",status=\"2xx\"} 1\n"),
  )
}
