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

///|
async test "checked decimal guard recognizes constrained single-segment captures" {
  let pattern = "/reports/{report_id:\\w+}"
  guard DecimalParamGuard::for_pattern(pattern, "report_id") is Some(decimal) else {
    fail("word constraint still captures one segment")
  }
  assert_true(
    DecimalParamGuard::for_pattern("/reports/{report_id:\\d+}", "report_id")
    is Some(_),
  )
  let app = App::new()
    .try_get(
      pattern,
      req => {
        let id : Int64 = req.param_typed("report_id")
        Response::text(req.path_param("report_id") + ":" + id.to_string())
      },
      guards=[decimal],
    )
    .name_route("report", Get, pattern)
  // The word pattern reverses both values; the guard only narrows dispatch.
  for
    (value, status, expected) in [
      ("007", 200, Some("007:7")),
      ("draft", 404, None),
    ] {
    let target = app.url_for("report", params=Map([("report_id", value)]))
    assert_eq(target, "/reports/" + value)
    let req = Request::new(
      @http.Request::new(
        verb=Get,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    let response = app.handle(req).inner()
    assert_eq(response.status().code, status)
    if expected is Some(text) {
      assert_eq(response.body().bytes_of(), @utf8.encode(text))
    }
  }
}

///|
test "checked decimal guard rejects duplicated constrained capture names" {
  for
    pattern in [
      "/reports/{id}/{id:\\d+}", "/reports/{id:\\w+}/{id}", "/reports/{id:\\w+}/{id:\\d+}",
      "/reports/{id:\\w+}/{id:*}",
    ] {
    assert_true(DecimalParamGuard::for_pattern(pattern, "id") is None)
  }
}
