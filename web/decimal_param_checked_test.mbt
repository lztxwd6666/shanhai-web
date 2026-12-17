///|
async test "checked decimal guard verifies its capture without changing route reversal" {
  let pattern = "/reports/{report_id}"
  guard DecimalParamGuard::for_pattern(pattern, "report_id") is Some(decimal) else {
    fail("valid report capture")
  }
  assert_true(DecimalParamGuard::for_pattern(pattern, "page_id") is None)
  assert_true(
    DecimalParamGuard::for_pattern("/reports/{files:*}", "files") is None,
  )
  let app = App::new()
    .try_get(
      pattern,
      req => Response::text(req.param("report_id").unwrap_or("")),
      guards=[decimal],
    )
    .name_route("report", Get, pattern)
  // Guard decisions remain deliberately separate from reverse routing.
  assert_eq(
    app.url_for("report", params=Map([("report_id", "draft")])),
    "/reports/draft",
  )
  let target = app.url_for("report", params=Map([("report_id", "007")]))
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target~,
      version=Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let response = app.handle(req).inner()
  assert_eq(response.status().code, 200)
  assert_eq(response.body().bytes_of(), b"007")
}
