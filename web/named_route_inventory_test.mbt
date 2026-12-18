///|
test "named route inventory sorts aliases and keeps full declarations" {
  let called = @ref.Ref(0)
  let app = @web.App::new()
    .try_get("/health", _ => @web.Response::text("ready"))
    .group("/catalog")
    .try_get("/café/{item}", _ => {
      called.val += 1
      @web.Response::text("book")
    })
    .try_post("/café/{item}", _ => @web.Response::no_content())
    .name_route("z-read", @http.Get, "/café/{item}")
    .name_route("a-write", @http.Post, "/café/{item}")
    .name_route("m-featured", @http.Get, "/café/{item}")
    .done()
  app.check()
  let read : @web.NamedRouteInfo = {
    verb: "GET",
    pattern: "/catalog/café/{item}",
  }
  let write : @web.NamedRouteInfo = {
    verb: "POST",
    pattern: "/catalog/café/{item}",
  }
  assert_eq(app.route_count(), 3)
  assert_eq(app.named_routes(), [
    ("a-write", write),
    ("m-featured", read),
    ("z-read", read),
  ])
  assert_eq(called.val, 0)
}

///|
test "named route inventory snapshots do not change bindings or earlier apps" {
  let base = @web.App::new().try_get("/books", _ => @web.Response::text("books"))
  let books = base.name_route("books", @http.Get, "/books")
  let names = books.named_routes()
  let expanded = books
    .try_get("/music", _ => @web.Response::text("music"))
    .name_route("music", @http.Get, "/music")
  assert_true(base.named_routes().is_empty())
  assert_eq(names, books.named_routes())
  assert_eq(expanded.named_routes().map(entry => entry.0), ["books", "music"])
  names.clear()
  assert_eq(books.named_routes().map(entry => entry.0), ["books"])
  assert_eq(books.url_for("books"), "/books")
  assert_eq(books.named_route("music"), None)
}
