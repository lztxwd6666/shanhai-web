///|
/// HEAD falls back to GET (RFC 9110 §9.3.2), and that fallback must be one
/// resolve pass, not two.
///
/// `lookup` used to call `resolve(Head)` and, on a miss, `resolve(Get)`. On a
/// dynamic GET route the first call also ran the 405 probe — matching every
/// dynamic bucket and running the route's guard — so a HEAD request matched the
/// route twice and ran its guard twice. `resolve` now takes the verb list, so
/// HEAD and its GET fallback are searched in one pass with one probe.

///|
struct CountingGuard4 {
  calls : @ref.Ref[Int32]
  accept : Bool
}

///|
pub impl Guard for CountingGuard4 with fn check(self, _req) {
  self.calls.val = self.calls.val + 1
  self.accept
}

///|
async fn r4_request(
  app : App,
  verb : @http.Method,
  target : String,
) -> Response {
  app.handle(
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
}

///|
/// A HEAD request answered by a dynamic GET route runs its guard once.
async test "HEAD fallback runs a dynamic GET guard once" {
  let calls = @ref.Ref(0)
  let gate : &Guard = CountingGuard4::{ calls, accept: true, }
  let app = App::new()
  let app = app.route(@http.Method::Get, "/u/{id}", _ => Response::text("g"), guards=[
    gate,
  ]) catch {
    _ => fail("route")
  }
  let res = r4_request(app, @http.Method::Head, "/u/7")
  assert_eq(res.inner().status().code, 200)
  assert_eq(calls.val, 1, msg="guard ran \{calls.val} times for one HEAD")
}

///|
/// A HEAD request whose GET route is rejected is a 404, and the rejecting
/// guard also runs once.
async test "HEAD fallback runs a rejecting GET guard once" {
  let calls = @ref.Ref(0)
  let gate : &Guard = CountingGuard4::{ calls, accept: false, }
  let app = App::new()
  let app = app.route(@http.Method::Get, "/u/{id}", _ => Response::text("g"), guards=[
    gate,
  ]) catch {
    _ => fail("route")
  }
  let res = r4_request(app, @http.Method::Head, "/u/7")
  assert_eq(res.inner().status().code, 404)
  assert_eq(calls.val, 1, msg="guard ran \{calls.val} times")
}

///|
/// HEAD on a POST-only path is still 405 with POST in Allow, computed once.
async test "HEAD on a POST-only path is 405 with POST allowed" {
  let app = App::new()
  let app = app.post("/p", _ => Response::text("p")) catch {
    _ => fail("route")
  }
  let res = r4_request(app, @http.Method::Head, "/p")
  assert_eq(res.inner().status().code, 405)
  let allow = res.inner().headers().get("allow").unwrap_or("")
  assert_true(allow.contains("POST"), msg=allow)
  assert_false(allow.contains("GET"), msg=allow)
}

///|
/// An explicit HEAD route still wins over the GET fallback.
async test "an explicit HEAD route still wins" {
  let app = App::new()
  let app = app.get("/x", _ => Response::text("get")) catch { _ => fail("get") }
  let app = app.route(@http.Method::Head, "/x", _ => {
    Response::new(200).header("X-From", "head")
  }) catch {
    _ => fail("head")
  }
  let res = r4_request(app, @http.Method::Head, "/x")
  assert_eq(res.inner().headers().get("x-from"), Some("head"))
}

///|
async test "HEAD uses method preference within dynamic catalog routes" {
  let app = App::new()
    .try_get("/catalog/books/{slug}", _ => {
      Response::new(200).header("X-Catalog-Variant", "book")
    })
    .try_get("/catalog/books/latest", _ => {
      Response::new(200).header("X-Catalog-Variant", "latest")
    })
    .try_route(@http.Head, "/catalog/{section}/{slug}", _ => {
      Response::new(200).header("X-Catalog-Variant", "summary")
    })
  app.check()
  for
    (verb, path, expected) in [
      (@http.Head, "/catalog/books/harbor", "summary"),
      (@http.Get, "/catalog/books/harbor", "book"),
      (@http.Head, "/catalog/books/latest", "latest"),
    ] {
    let response = r4_request(app, verb, path).inner()
    assert_eq(response.status().code, 200)
    assert_eq(response.headers().get("X-Catalog-Variant"), Some(expected))
  }
  let request = Request::new(
    @http.Request::new(
      verb=@http.Head,
      target="/catalog/books/harbor",
      version=@http.Http11,
      headers=@http.Headers::new(),
      body=b"",
    ),
    [],
  )
  let get_first = app.resolve_verbs(request, [@http.Get, @http.Head])
  let response = app.handle_resolved(request, get_first).inner()
  assert_eq(response.status().code, 200)
  assert_eq(response.headers().get("X-Catalog-Variant"), Some("book"))
}
