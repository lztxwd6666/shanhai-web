///|
async test "a custom page extractor keeps its documented Int32 defaults" {
  let app = @web.App::new().try_get("/items", req => {
    let page : @doc_snippets.Page = @web.extract(req)
    let @doc_snippets.Page(number) = page
    @web.Response::text(number.to_string())
  })
  for
    (target, expected) in [
      ("/items", "1"),
      ("/items?page=7", "7"),
      ("/items?page=wrong", "1"),
      ("/items?page=2147483647", "2147483647"),
      ("/items?page=-2147483648", "-2147483648"),
      ("/items?page=2147483648", "1"),
      ("/items?page=-2147483649", "1"),
    ] {
    let response = @testkit.TestRequest::new(@http.Get, target).send(app)
    assert_eq(response.status(), 200)
    let actual = response.text()
    assert_eq(
      actual,
      expected,
      msg="\{target}: got \{actual}, expected \{expected}",
    )
  }
}
