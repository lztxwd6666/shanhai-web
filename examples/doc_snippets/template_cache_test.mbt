///|
async test "rendered template bytes go through the cache and HTML response" {
  let cache = @cache.Lru::new()
  let app = @web.App::new().try_get("/welcome", _ => {
    let bytes = @cache.get_or_load(cache, "page:welcome", ttl_s=0L, () => {
      @template.Template::new([
        @template.Piece::Text("<h1>"),
        @template.Piece::Value("Café & tea"),
        @template.Piece::Text("</h1>"),
      ]).render_utf8()
    })
    @web.Response::bytes(bytes).header(
      "Content-Type", "text/html; charset=utf-8",
    )
  })
  let response = @testkit.TestRequest::new(@http.Get, "/welcome").send(app)
  assert_eq(response.status(), 200)
  assert_eq(response.header("Content-Type"), Some("text/html; charset=utf-8"))
  assert_eq(response.body(), b"<h1>Caf\xc3\xa9 &amp; tea</h1>")
  assert_eq(@cache.Cache::get(cache, "page:welcome"), Some(response.body()))
}
