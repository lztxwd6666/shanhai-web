///|
#derive(FromJson)
struct ReportSummary {
  title : String
  count : Int32
}

///|
async test "decode a JSON response into the assertion type" {
  let app = @web.App::new().try_get("/summary", _ => {
    @web.Response::json(@json.parse("{\"title\":\"Inventory\",\"count\":3}"))
  })
  let response = @testkit.TestRequest::new(@http.Get, "/summary").send(app)
  let summary : ReportSummary = response.json_as()
  assert_eq(summary.title, "Inventory")
  assert_eq(summary.count, 3)
  assert_eq(
    response.json(),
    @json.parse("{\"title\":\"Inventory\",\"count\":3}"),
  )
}
