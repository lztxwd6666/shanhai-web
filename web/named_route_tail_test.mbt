///|
async test "named catch-all reverses decoded segments with a canonical empty tail" {
  let seen : Array[(String?, String?)] = []
  let app = App::new()
    .try_get("/library/{section}/{item:*}", req => {
      seen.push((req.param("section"), req.param("item")))
      Response::text("item")
    })
    .name_route_with_tail("library", @http.Get, "/library/{section}/{item:*}")
  let params = Map([("section", "new books")])
  let full = app.url_for_with_tail("library", params~, tail=[
    "été", "Volume 1",
  ])
  let empty = app.url_for_with_tail("library", params~, tail=[])
  assert_eq(full, "/library/new%20books/%C3%A9t%C3%A9/Volume%201")
  assert_eq(empty, "/library/new%20books/")
  for target in [full, empty] {
    let req = Request::new(
      @http.Request::new(
        verb=@http.Get,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    assert_eq(app.handle(req).inner().status().code, 200)
  }
  assert_eq(seen, [
    (Some("new books"), Some("été/Volume 1")),
    (Some("new books"), Some("")),
  ])
  let deferred = try {
    ignore(app.url_for("library", params~))
    false
  } catch {
    NamedRouteError::UnsupportedCatchAll("library") => true
    err => raise err
  }
  assert_true(deferred)
}
