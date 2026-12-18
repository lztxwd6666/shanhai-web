///|
async test "a nested group can name a route and keep registering siblings" {
  let reports_layer = @web.Layer::new("reports", async fn(req, next) {
    next.call(req).header("X-Section", "reports")
  })
  let reports = @web.App::new()
    .group("/teams/{team}")
    .group("/reports/", layers=[reports_layer])
    .try_get("latest/{period}", req => {
      let team = req.param("team").unwrap_or("")
      let period = req.param("period").unwrap_or("")
      @web.Response::text(team + ":" + period)
    })
  let named = reports.name_route("latest-report", @http.Get, "latest/{period}")
  assert_eq(reports.done().named_route("latest-report"), None)
  let app = named
    .try_get("/archive", _ => @web.Response::text("archive"))
    .done()
  app.check()
  let info : @web.NamedRouteInfo = {
    verb: "GET",
    pattern: "/teams/{team}/reports/latest/{period}",
  }
  assert_eq(app.named_route("latest-report"), Some(info))
  let target = app.url_for(
    "latest-report",
    params=Map([("team", "Studio 7"), ("period", "été")]),
  )
  assert_eq(target, "/teams/Studio%207/reports/latest/%C3%A9t%C3%A9")
  for
    (target, expected) in [
      (target, "Studio 7:été"),
      ("/teams/Studio%207/reports/archive", "archive"),
    ] {
    let req = @web.Request::new(
      @http.Request::new(
        verb=@http.Get,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    let res = app.handle(req).inner()
    assert_eq(res.status().code, 200)
    assert_eq(res.headers().get("X-Section"), Some("reports"))
    assert_eq(res.body().bytes_of(), @utf8.encode(expected))
  }
}

///|
test "group route names use app-wide uniqueness and full pattern diagnostics" {
  let app = @web.App::new()
    .try_get("/about", _ => @web.Response::text("about"))
    .name_route("read", @http.Get, "/about")
  let library = app
    .group("/library")
    .try_get("/books", _ => @web.Response::text("books"))
    .try_get("/archive/{path:*}", _ => @web.Response::text("archive"))
  let duplicate = try {
    ignore(library.name_route("read", @http.Get, "/books"))
    false
  } catch {
    @web.NamedRouteError::DuplicateName("read") => true
    err => raise err
  }
  assert_true(duplicate)
  assert_eq(library.done().url_for("read"), "/about")
  let wrong_method = try {
    ignore(library.name_route("write", @http.Post, "books"))
    false
  } catch {
    @web.NamedRouteError::UnregisteredRoute(
      verb="POST",
      pattern="/library/books",
    ) => true
    err => raise err
  }
  assert_true(wrong_method)
  let catch_all = try {
    ignore(library.name_route("archive", @http.Get, "/archive/{path:*}"))
    false
  } catch {
    @web.NamedRouteError::UnsupportedCatchAll("archive") => true
    err => raise err
  }
  assert_true(catch_all)
}
