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
