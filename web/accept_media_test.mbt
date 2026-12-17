///|
test "explicit offers use Accept specificity and server tie order" {
  let offers = ["application/json", "text/html"]
  let cases : Array[(Array[String], String?)] = [
    ([], Some("application/json")),
    (["text/*;q=0.8", "application/json;q=0.3"], Some("text/html")),
    (["*/*;q=0.9, text/html;q=0"], Some("application/json")),
    (["*/*;q=0.9, application/json;q=0"], Some("text/html")),
    (["application/json;q=0, text/html;q=0"], None),
    (["text/html, APPLICATION/JSON"], Some("application/json")),
    (
      ["text/html;profile=\"news,print\", application/json;q=0.4"],
      Some("application/json"),
    ),
  ]
  for (fields, expected) in cases {
    let headers = @http.Headers::new()
    for field in fields {
      headers.add("Accept", field)
    }
    let req = Request::new(
      @http.Request::new(
        verb=Get,
        target="/report",
        version=Http11,
        headers~,
        body=b"",
      ),
      [],
    )
    assert_eq(req.negotiate_media_type(offers), expected)
  }
}
