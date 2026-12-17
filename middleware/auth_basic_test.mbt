///|
async test "Basic verifier receives Unicode and password colons without storing credentials" {
  let mut verifications = 0
  guard basic_auth(realm="Reports", key="principal", verify=(user, password) => {
      verifications += 1
      if user == "José" && password == "report:reader" {
        Some("reader")
      } else {
        None
      }
    })
    is Some(layer) else {
    fail("valid realm")
  }
  let app = @web.App::new()
    .wrap(layer)
    .try_get("/report", _ => @web.Response::text("ok"))
  let legitimate = @base64.encode(
    @utf8.encode("José:report:reader"),
    padding=true,
  )
  let unrecognized = @base64.encode(
    @utf8.encode("Maya:report:reader"),
    padding=true,
  )
  for
    (credential, status, principal) in [
      (None, 401, None),
      (Some(unrecognized), 401, None),
      (Some(legitimate), 200, Some("reader")),
    ] {
    let headers = @http.Headers::new()
    if credential is Some(text) {
      headers.add("Authorization", "bAsIc " + text)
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
        Some("Basic realm=\"Reports\", charset=\"UTF-8\"")
      } else {
        None
      },
    )
  }
  assert_eq(verifications, 2)
}
