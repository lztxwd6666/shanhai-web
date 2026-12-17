///|
async test "async identity policy fails closed when unavailable" {
  let decisions : Array[String] = []
  let mut handled = 0
  let app = @web.App::new()
    .wrap(
      authorize_identity_async(key="principal", decide=async fn(name) {
        @async.pause()
        decisions.push(name)
        match name {
          "editor" => IdentityAuthorization::Allow
          "reader" => IdentityAuthorization::Deny
          _ => IdentityAuthorization::Unavailable
        }
      }),
    )
    .try_get("/report", _ => {
      handled += 1
      @web.Response::text("report")
    })
  for
    (principal, status) in [
      (None, 403),
      (Some("reader"), 403),
      (Some("backup-editor"), 503),
      (Some("editor"), 200),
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
    if principal is Some(name) {
      req.extensions().set("principal", name)
    }
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status)
    assert_eq(response.headers().get("WWW-Authenticate"), None)
  }
  assert_eq(decisions, ["reader", "backup-editor", "editor"])
  assert_eq(handled, 1)
}
