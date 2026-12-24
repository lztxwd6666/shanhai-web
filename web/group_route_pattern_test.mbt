///|
async test "nested group exposes registration spelling for guards and named routes" {
  let reports = App::new().group("/teams/{team}/").group("/reports/")
  let pattern = reports.route_pattern("latest")
  assert_eq(pattern, "/teams/{team}/reports/latest")
  assert_eq(reports.route_pattern(""), "/teams/{team}/reports")
  assert_eq(reports.route_pattern("/"), "/teams/{team}/reports/")
  guard DecimalParamGuard::for_pattern(pattern, "team") is Some(team_digits) else {
    fail("prefix capture")
  }
  let app = reports
    .try_get("latest", req => Response::text(req.param("team").unwrap_or("")), guards=[
      team_digits,
    ])
    .done()
    .name_route("latest-report", Get, pattern)
  let target = app.url_for("latest-report", params=Map([("team", "007")]))
  assert_eq(target, "/teams/007/reports/latest")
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
async test "a relative group route also mounts without a prefix" {
  for
    (mount, target) in [
      ("", "/books/latest"),
      ("/", "/books/latest"),
      ("/catalog/", "/catalog/books/latest"),
    ] {
    let group = App::new().group(mount)
    let app = group
      .try_get("books/latest", _ => Response::text("latest"))
      .done()
    let response = group_call(app, target, @http.Headers::new())
    assert_eq(response.inner().status().code, 200)
    assert_eq(group_body(response), "latest")
    app.check()
    let pattern = group.route_pattern("books/latest")
    assert_eq(pattern, target)
    assert_eq(
      app.name_route("latest", @http.Get, pattern).url_for("latest"),
      target,
    )
  }
}

///|
async test "the same empty group index mounts at root or a named prefix" {
  for (mount, expected) in [("", "/"), ("/", "/"), ("/catalog/", "/catalog")] {
    // Empty nesting adds no separator, even when both prefixes are empty.
    let group = App::new().group(mount).group("")
    let app = group
      .get("", req => Response::text(req.matched_route_pattern().unwrap_or("")))
      .name_route("index", @http.Get, "")
      .done()
    app.check()
    assert_eq(group.route_pattern(""), expected)
    assert_eq(app.url_for("index"), expected)
    let reply = group_call(app, expected, @http.Headers::new())
    assert_eq(reply.inner().status().code, 200)
    assert_eq(group_body(reply), expected)
  }
  // Only relative group indexes change; a direct empty pattern stays invalid.
  let invalid = App::new().try_get("", _ => Response::no_content())
  assert_eq(invalid.invalid_patterns(), [""])
}
