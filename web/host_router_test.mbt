///|
async test "host router dispatches independent apps and preserves its default" {
  let fallback = App::new().try_get("/catalog", _ => Response::text("default"))
  let books = App::new()
    .try_get("/catalog", _ => Response::text("books"))
    .try_post("/orders", _ => Response::text("order"))
  let music = App::new().try_get("/catalog", _ => Response::text("music"))
  let initial = HostRouter::new(fallback)
  let router = initial
    .with_host("Books.Example.", books)
    .with_host("music.example", music)
  for
    (selected, host, target, status, expected) in [
      (router, Some("books.example:8443"), "/catalog", 200, Some("books")),
      (router, Some("MUSIC.EXAMPLE"), "/catalog", 200, Some("music")),
      (router, Some("info.example"), "/catalog", 200, Some("default")),
      (router, None, "/catalog", 200, Some("default")),
      (initial, Some("books.example"), "/catalog", 200, Some("default")),
      (router, Some("books.example"), "/orders", 405, None),
      (router, Some("music.example"), "/orders", 404, None),
    ] {
    let headers = @http.Headers::new()
    if host is Some(host) {
      headers.set("Host", host)
    }
    let request = Request::new(
      @http.Request::new(verb=Get, target~, version=Http11, headers~, body=b""),
      [],
    )
    let response = selected.handle(request).inner()
    assert_eq(response.status().code, status)
    if expected is Some(expected) {
      assert_eq(response.body().bytes_of(), @utf8.encode(expected))
    }
  }
}

///|
test "host router rejects duplicate normalized registrations" {
  let app = App::new()
  let router = HostRouter::new(app).with_host("Books.Example.", app)
  let rejected = try {
    ignore(router.with_host("books.example:8443", app))
    false
  } catch {
    HostRouteError::DuplicateHost("books.example") => true
    _ => false
  }
  assert_true(rejected)
}
