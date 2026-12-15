///|
async test "query fixture appends encoded values without modifying the base" {
  let app = @web.App::new().try_get("/search", req => {
    @web.Response::json(req.query().get_all("tag"))
  })
  let base = @testkit.TestRequest::new(@http.Get, "/search?tag=books#results")
  let search = base
    .with_query_param("tag", "art & design")
    .with_query_param("tag", "C++")
  assert_eq(base.send(app).json(), @json.parse("[\"books\"]"))
  assert_eq(
    search.send(app).json(),
    @json.parse("[\"books\",\"art & design\",\"C++\"]"),
  )
  for target in ["/search", "/search?", "/search#results"] {
    let fixture = @testkit.TestRequest::new(@http.Get, target).with_query_param(
      "tag", "café",
    )
    assert_eq(fixture.send(app).json(), @json.parse("[\"café\"]"))
  }
}
