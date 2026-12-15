///|
async test "middleware can read the configured body limit of direct and grouped routes" {
  let info = @web.Layer::new("route-info", async fn(req, next) {
    next
    .call(req)
    .header(
      "X-Route-Limit",
      next.body_limit().map(n => n.to_string()).unwrap_or("default"),
    )
  })
  let inside = @web.Layer::new("group-info", async fn(req, next) {
    next
    .call(req)
    .header(
      "X-Group-Limit",
      next.body_limit().map(n => n.to_string()).unwrap_or("default"),
    )
  })
  let app = @web.App::new()
    .try_post("/report", _ => @web.Response::text("report"), body_limit=128L)
    .group("/drafts", layers=[inside])
    .try_post("/report", _ => @web.Response::text("draft"), body_limit=256L)
    .done()
    .wrap(info)
  let direct = @testkit.TestRequest::new(@http.Post, "/report").send(app)
  assert_eq(direct.header("x-route-limit"), Some("128"))
  let grouped = @testkit.TestRequest::new(@http.Post, "/drafts/report").send(
    app,
  )
  assert_eq(grouped.header("x-route-limit"), Some("256"))
  assert_eq(grouped.header("x-group-limit"), Some("256"))
  assert_eq(grouped.text(), "draft")
}
