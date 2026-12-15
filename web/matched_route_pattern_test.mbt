///|
async test "dispatch exposes the selected full registration pattern" {
  let seen : Array[String?] = []
  let app = @web.App::new().wrap(
    @web.Layer::new("observe", (req, next) => {
      seen.push(req.matched_route_pattern())
      next.call(req)
    }),
  )
  let app = app
    .group("/library")
    .get("/books/{id}", req => {
      @web.Response::text(req.matched_route_pattern().unwrap_or("none"))
    })
    .done()
  for
    (verb, target, resolved) in [
      (@http.Get, "/library/books/42", false),
      (@http.Get, "/library/books/73", true),
      (@http.Head, "/library/books/11", true),
      (@http.Get, "/other", false),
      (@http.Options, "*", true),
    ] {
    let req = @web.Request::new(
      @http.Request::new(
        verb~,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    )
    if resolved {
      ignore(app.handle_resolved(req.with_body(b""), app.lookup(req)))
    } else {
      ignore(app.handle(req))
    }
  }
  let pattern = Some("/library/books/{id}")
  assert_eq(seen, [pattern, pattern, pattern, None, None])
}
