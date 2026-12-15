///|
async test "form fixtures send decoded fields to a form handler in order" {
  let app = @web.App::new().try_post("/filters", req => {
    @web.Response::json(req.form().get_all("tag"))
  })
  let base = @testkit.TestRequest::new(@http.Post, "/filters")
  let fixture = base.with_form([
    ("tag", "art & design"),
    ("tag", "C++"),
    ("tag", "café"),
  ])
  let response = fixture.send(app)
  assert_eq(response.status(), 200)
  assert_eq(
    response.json(),
    @json.parse("[\"art & design\",\"C++\",\"café\"]"),
  )
  assert_eq(base.send(app).status(), 415)
}
