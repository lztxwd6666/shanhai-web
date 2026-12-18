///|
async test "a submitted HTML form redirects to a repeatable GET receipt" {
  let saves : Array[String] = []
  let app = @web.App::new()
    .try_get("/reading-settings", _ => {
      @web.Response::html(
        "<form method=\"post\" action=\"/reading-settings\"><button name=\"layout\" value=\"compact\">Save compact layout</button></form>",
      )
    })
    .try_post("/reading-settings", req => {
      guard req.form().get("layout") is Some("compact") else {
        return @web.Response::text("Choose the compact layout").status(400)
      }
      saves.push("compact")
      @web.Response::see_other("/reading-settings/saved")
    })
    .try_get("/reading-settings/saved", _ => {
      @web.Response::html(
        if saves.is_empty() {
          "<p>No layout saved.</p>"
        } else {
          "<p>Compact layout saved.</p>"
        },
      )
    })
  let form = @testkit.TestRequest::new(@http.Get, "/reading-settings").send(app)
  assert_eq(form.header("Content-Type"), Some("text/html; charset=utf-8"))
  assert_true(
    form.text().contains("<form method=\"post\" action=\"/reading-settings\">"),
  )
  assert_true(form.text().contains("name=\"layout\" value=\"compact\""))
  assert_true(saves.is_empty())

  let submitted = @testkit.TestRequest::new(@http.Post, "/reading-settings")
    .with_form([("layout", "compact")])
    .send(app)
  assert_eq(submitted.status(), 303)
  assert_eq(submitted.body(), b"")
  assert_eq(submitted.header_values("Location"), ["/reading-settings/saved"])
  let location = submitted.header("Location").unwrap()

  // TestKit does not follow a redirect. Request the receipt and then refresh it.
  for _ in 0..<2 {
    let receipt = @testkit.TestRequest::new(@http.Get, location).send(app)
    assert_eq(receipt.status(), 200)
    assert_eq(receipt.header("Content-Type"), Some("text/html; charset=utf-8"))
    assert_eq(receipt.body(), b"<p>Compact layout saved.</p>")
  }
  assert_eq(saves, ["compact"])
}
