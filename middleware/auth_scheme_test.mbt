///|
async test "both bearer adapters accept ordinary case-insensitive schemes" {
  let sync_layer = bearer(config=BearerConfig::fixed(token="Report-Key"))
  let async_layer = bearer_async(verify=async fn(token) {
    @async.pause()
    if token == "Report-Key" {
      Accepted("reader")
    } else {
      Rejected
    }
  })
  for layer in [sync_layer, async_layer] {
    let app = @web.App::new()
      .wrap(layer)
      .try_get("/report", _ => @web.Response::text("ok"))
    for
      value in ["Bearer Report-Key", "bearer Report-Key", "bEaReR   Report-Key"] {
      let headers = @http.Headers::new()
      headers.add("Authorization", value)
      let req = @web.Request::new(
        @http.Request::new(
          verb=@http.Get,
          target="/report",
          version=@http.Http11,
          headers~,
          body=b"",
        ),
        [],
      )
      assert_eq(app.handle(req).inner().status().code, 200)
    }
  }
}
