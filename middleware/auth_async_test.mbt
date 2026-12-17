///|
async test "async bearer distinguishes identity, refusal and unavailable verification" {
  let mut checked = 0
  let mut handled = 0
  let app = @web.App::new()
    .wrap(
      bearer_async(key="principal", verify=async fn(token) {
        checked += 1
        @async.pause()
        match token {
          "credential-fixture" => Accepted("reader")
          "maintenance-fixture" => Unavailable
          _ => Rejected
        }
      }),
    )
    .try_get("/report", req => {
      handled += 1
      @web.Response::text(identity(req, key="principal").unwrap_or(""))
    })
  for
    (token, status, principal) in [
      (None, 401, None),
      (Some("other-fixture"), 401, None),
      (Some("maintenance-fixture"), 503, None),
      (Some("credential-fixture"), 200, Some("reader")),
    ] {
    let headers = @http.Headers::new()
    if token is Some(value) {
      headers.add("Authorization", "bEaReR " + value)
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
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status)
    assert_eq(identity(req, key="principal"), principal)
    assert_eq(
      response.headers().get("WWW-Authenticate"),
      if status == 401 {
        Some("Bearer")
      } else {
        None
      },
    )
  }
  assert_eq(checked, 3)
  assert_eq(handled, 1)
}
