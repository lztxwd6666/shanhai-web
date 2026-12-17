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
