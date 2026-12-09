///|
/// A 500 is logged with its detail; a 4xx is not. The classification is what
/// the `HttpError::Internal` doc comment promises ("details are logged, never
/// sent") and it used to be untested — the existing test only checked that the
/// body is safe, never that the detail reaches a log.
test "only a 500 produces a log line, and it carries the detail" {
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/users/7",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  match internal_log_line(HttpError::Internal("db password leaked"), "u", req) {
    Some(line) => {
      assert_true(line.contains("500"), msg="the line must name the status")
      assert_true(
        line.contains("GET /users/7"),
        msg="the line must name the request",
      )
      assert_true(
        line.contains("service=u"),
        msg="the line must name the service",
      )
      assert_true(
        line.contains("db password leaked"),
        msg="the line must carry the detail the client never sees",
      )
    }
    None => fail("a 500 must be logged")
  }
  // A 4xx is the client's mistake and is already in the access log.
  assert_true(
    internal_log_line(HttpError::NotFound("no such user"), "u", req) is None,
  )
  assert_true(internal_log_line(HttpError::BadRequest("bad"), "u", req) is None)
}
