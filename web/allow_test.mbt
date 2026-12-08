///|
/// `Allow` must describe what the server actually supports, not just the verbs
/// that were registered: GET implies HEAD, and every known path answers OPTIONS
/// automatically (RFC 9110 §10.2.1, §9.3.2).

///|
async fn allow_for(app : App, verb : @http.Method, target : String) -> String {
  let res = app.handle(
    Request::new(
      @http.Request::new(
        verb~,
        target~,
        version=@http.Http11,
        headers=@http.Headers::new(),
        body=b"",
      ),
      [],
    ),
  )
  res.inner().headers().get("allow").unwrap_or("")
}

///|
async test "405 on a GET route advertises HEAD and OPTIONS" {
  let app = App::new()
  let app = app.get("/g", _ => Response::text("g")) catch { _ => fail("g") }
  assert_eq(allow_for(app, @http.Method::Delete, "/g"), "GET, HEAD, OPTIONS")
}

///|
async test "405 on a POST-only route does not advertise HEAD" {
  let app = App::new()
  let app = app.post("/p", _ => Response::text("p")) catch { _ => fail("p") }
  assert_eq(allow_for(app, @http.Method::Get, "/p"), "POST, OPTIONS")
}

///|
async test "the automatic OPTIONS answer advertises the same list" {
  let app = App::new()
  let app = app.get("/g", _ => Response::text("g")) catch { _ => fail("g") }
  assert_eq(
    allow_for(app, @http.Method::Options, "/g"),
    "GET, HEAD, OPTIONS",
  )
}

///|
async test "an explicit HEAD route is listed once" {
  let app = App::new()
  let app = app.get("/h", _ => Response::text("g")) catch { _ => fail("g") }
  let app = app.route(@http.Method::Head, "/h", _ => Response::new(200)) catch {
    _ => fail("h")
  }
  assert_eq(allow_for(app, @http.Method::Delete, "/h"), "GET, HEAD, OPTIONS")
}
