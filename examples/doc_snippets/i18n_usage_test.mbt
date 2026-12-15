///|
async test "localization quickstart retains its hello route" {
  let app = @doc_snippets.i18n_usage()
  let response = @testkit.TestRequest::new(@http.Get, "/hello")
    .with_header("Accept-Language", "zh-CN")
    .send(app)
  assert_eq(response.status(), 200)
  assert_eq(response.text(), "你好")
  assert_eq(response.header("Content-Language"), Some("zh"))
  assert_eq(response.header("Vary"), Some("Accept-Language"))
}
