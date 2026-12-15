///|
async test "a group can serve its exact prefix and its trailing-slash child" {
  let catalog_layer = @web.Layer::new("catalog", async fn(req, next) {
    next.call(req).header("X-Section", "catalog")
  })
  let app = @web.App::new()
    .group("/catalog/", layers=[catalog_layer])
    .try_get("", _ => @web.Response::text("collection"))
    .try_get("/", _ => @web.Response::text("index"))
    .done()
  let exact = @testkit.TestRequest::new(@http.Get, "/catalog").send(app)
  assert_eq(exact.status(), 200)
  assert_eq(exact.text(), "collection")
  assert_eq(exact.header("X-Section"), Some("catalog"))
  let slash = @testkit.TestRequest::new(@http.Get, "/catalog/").send(app)
  assert_eq(slash.status(), 200)
  assert_eq(slash.text(), "index")
  assert_eq(slash.header("X-Section"), Some("catalog"))
  app.check()
}

///|
async test "an exact nested prefix receives the parent route parameter" {
  let app = @web.App::new()
    .group("/stores/{store}")
    .group("/catalog")
    .get("", req => @web.Response::text(req.path_param("store")))
    .done()
  app.check()
  let exact = @testkit.TestRequest::new(@http.Get, "/stores/42/catalog").send(
    app,
  )
  assert_eq(exact.status(), 200)
  assert_eq(exact.text(), "42")
  let slash = @testkit.TestRequest::new(@http.Get, "/stores/42/catalog/").send(
    app,
  )
  assert_eq(slash.status(), 404)
}
