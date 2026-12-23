///|
test "buffered request trailers remain a separate snapshot" {
  let req = Request::new(
    @http.Request::new(
      verb=@http.Post,
      target="/report",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"Oak",
    ),
    [],
  )
  assert_eq(req.completed_trailers(), None)
  let source = [("x-report-rows", "1")]
  let completed = req.with_completed_trailers(source)
  source[0] = ("x-report-rows", "2")
  guard completed.completed_trailers() is Some(result) else {
    fail("missing request trailer snapshot")
  }
  result[0] = ("x-report-rows", "3")
  assert_eq(completed.completed_trailers(), Some([("x-report-rows", "1")]))
  assert_eq(completed.header("x-report-rows"), None)
  assert_eq(completed.body(), b"Oak")
}
