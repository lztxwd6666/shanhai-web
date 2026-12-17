///|
/// Runnable layered policy example: the verifier maps fixture credentials to
/// identities, then the application maps identities to route permissions.
async test "nested administration policy does not restrict public or reader routes" {
  let auth = bearer(
    config=BearerConfig::custom(verify=token => {
      match token {
        "reader-fixture" => Some("reader")
        "editor-fixture" => Some("editor")
        _ => None
      }
    }),
  )
  let may_edit = authorize_identity(allow=name => name == "editor")
  let mut edits = 0
  let app = @web.App::new()
    .try_get("/status", _ => @web.Response::text("status"))
    .group("/api", layers=[auth])
    .try_get("/reports", _ => @web.Response::text("reports"))
    .group("/editor", layers=[may_edit])
    .try_get("/preview", _ => {
      edits += 1
      @web.Response::text("preview")
    })
    .done()

  let cases : Array[(String, String?, Int32)] = [
    ("/status", None, 200),
    ("/api/reports", Some("reader-fixture"), 200),
    ("/api/editor/preview", None, 401),
    ("/api/editor/preview", Some("reader-fixture"), 403),
    ("/api/editor/preview", Some("editor-fixture"), 200),
  ]
  for (target, token, status) in cases {
    let headers = @http.Headers::new()
    if token is Some(value) {
      headers.add("Authorization", "Bearer " + value)
    }
    let req = @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target~,
        version=@http.Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status, msg=target)
    assert_eq(
      response.headers().get("WWW-Authenticate"),
      if status == 401 {
        Some("Bearer")
      } else {
        None
      },
    )
  }
  assert_eq(edits, 1)
}
