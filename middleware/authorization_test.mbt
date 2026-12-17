///|
async test "identity policy separates authentication from authorization" {
  for
    (mode, status) in [
      ("allow", 200),
      ("deny", 403),
      ("missing", 403),
      ("unauthenticated", 401),
    ] {
    let mut handled = false
    let auth = bearer(
      config=BearerConfig::custom(verify=token => {
        if token == "reader" || token == "visitor" {
          Some(token)
        } else {
          None
        }
      }),
    )
    let policy = authorize_identity(allow=name => name == "reader")
    let app = @web.App::new()
    let app = if mode == "missing" { app } else { app.wrap(auth) }
    let app = app
      .wrap(policy)
      .try_get("/report", _ => {
        handled = true
        @web.Response::text("ok")
      })
    let headers = @http.Headers::new()
    if mode == "allow" {
      headers.add("Authorization", "Bearer reader")
    } else if mode == "deny" {
      headers.add("Authorization", "Bearer visitor")
    }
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
    assert_eq(app.handle(req).inner().status().code, status)
    assert_eq(handled, status == 200)
  }
}
