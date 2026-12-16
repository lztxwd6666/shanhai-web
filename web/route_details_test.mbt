///|
test "route details expose explicit body settings in registration order" {
  let app = App::new()
    .try_get("/report", _ => Response::text("report"))
    .group("/drafts")
    .try_post(
      "/report",
      _ => Response::text("draft"),
      streaming=true,
      body_limit=512L,
    )
    .done()
  let details = app.route_details()
  assert_eq(details.map(detail => detail.route), app.routes())
  assert_eq(details[0].streaming, false)
  assert_eq(details[0].body_limit, None)
  assert_eq(details[1].route.pattern, "/drafts/report")
  assert_eq(details[1].streaming, true)
  assert_eq(details[1].body_limit, Some(512L))
}

///|
test "catalog route metadata snapshots each edition selector list" {
  let preview : &Guard = HeaderGuard::new("X-Catalog-Edition", value="preview")
  let revised : &Guard = HeaderGuard::new("X-Catalog-Revision")
  let selectors = [preview]
  let app = App::new().try_get(
    "/catalog/books",
    _ => Response::text("books"),
    guards=selectors,
  )
  selectors.push(revised)
  let app = app.try_get(
    "/catalog/music",
    _ => Response::text("music"),
    guards=selectors,
  )
  selectors.clear()
  let routes = app.routes()
  assert_eq(routes.map(route => route.pattern), [
    "/catalog/books", "/catalog/music",
  ])
  assert_eq(routes.map(route => route.guard_count), [1, 2])
  assert_eq(app.route_details().map(detail => detail.route), routes)
}
