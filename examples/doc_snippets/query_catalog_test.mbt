///|
async test "a catalog filter keeps plus signs and repeated categories" {
  let app = @web.App::new().try_get("/catalog", req => {
    @web.Response::json(req.query().get_all("category"))
  })
  let base = @testkit.TestRequest::new(@http.Get, "/catalog?category=books")
  let filtered = base
    .with_query_param("category", "A+B")
    .with_query_param("category", "Arts & crafts")
  assert_eq(
    filtered.send(app).json(),
    @json.parse("[\"books\",\"A+B\",\"Arts & crafts\"]"),
  )
  assert_eq(base.send(app).json(), @json.parse("[\"books\"]"))
}
