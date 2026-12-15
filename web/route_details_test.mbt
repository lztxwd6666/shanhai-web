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
