///|
async test "catalog pages reuse one escaped card and distinct slots" {
  let app = catalog_app()
  for
    (path, expected) in [
      (
        "/catalog", b"<main><h1>Catalog</h1><article>Caf\xc3\xa9 &amp; Tea</article><hr><article>Field Notes</article><footer>Catalog demo</footer></main>",
      ),
      (
        "/catalog/specials", b"<main><h1>Specials</h1><article>Caf\xc3\xa9 &amp; Tea</article><footer>Catalog demo</footer></main>",
      ),
    ] {
    let response = @testkit.TestRequest::new(@http.Get, path).send(app)
    assert_eq(response.status, 200)
    assert_eq(response.header("content-type"), Some("text/html; charset=utf-8"))
    assert_eq(response.body(), expected)
  }
}

///|
async test "catalog search composes the result list and redisplays its query" {
  let app = catalog_app()
  for
    (target, query, body) in [
      (
        "/catalog/search", "", "<article>Café &amp; Tea</article><hr><article>Field Notes</article>",
      ),
      (
        "/catalog/search?q=Caf%C3%A9+%26+Tea", "Café &amp; Tea", "<article>Café &amp; Tea</article>",
      ),
      (
        "/catalog/search?q=Stationery", "Stationery", "<p>No matching titles.</p>",
      ),
    ] {
    let response = @testkit.TestRequest::new(@http.Get, target).send(app)
    assert_eq(response.status, 200)
    assert_eq(response.header("content-type"), Some("text/html; charset=utf-8"))
    let expected = "<main><h1>Search catalog</h1><form action=\"/catalog/search\" method=\"get\"><label>Title <input name=\"q\" value=\"" +
      query +
      "\"></label><button>Search</button></form>" +
      body +
      "<footer>Catalog demo</footer></main>"
    assert_eq(response.text(), expected)
  }
}

///|
async test "catalog comparison redirects to a repeatable GET in submitted order" {
  let app = catalog_app()
  let response = @testkit.TestRequest::new(@http.Post, "/catalog/compare")
    .with_form([("item", "Field Notes"), ("item", "Café & Tea")])
    .send(app)
  assert_eq(response.status, 303)
  assert_eq(response.text(), "")
  guard response.header("location") is Some(target) else {
    fail("expected a result URL")
  }
  assert_eq(
    target, "/catalog/compare?item=Field%20Notes&item=Caf%C3%A9%20%26%20Tea",
  )
  let response = @testkit.TestRequest::new(@http.Get, target).send(app)
  assert_eq(response.status, 200)
  assert_eq(response.header("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(
    response.text(),
    "<main><h1>Compare catalog titles</h1><article>Field Notes</article><hr><article>Café &amp; Tea</article><footer>Catalog demo</footer></main>",
  )
}
