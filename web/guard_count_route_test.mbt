///|
/// The 405 probe must not re-evaluate routes the resolve pass already tried.
///
/// `resolve` runs a route's guards once when it is a candidate for the
/// requested verb. When none match, the 405 detection used to walk every verb
/// bucket — including the requested one — and run those same guards again and
/// re-match the same paths. A guard that does rate-limit accounting or I/O
/// then fired twice for a single 404/405 request.

///|
struct CountingDenyGuard {
  calls : @ref.Ref[Int32]
}

///|
pub impl Guard for CountingDenyGuard with fn check(self, _req) {
  self.calls.val = self.calls.val + 1
  false
}

///|
struct CountingAllowGuard {
  calls : @ref.Ref[Int32]
}

///|
pub impl Guard for CountingAllowGuard with fn check(self, _req) {
  self.calls.val = self.calls.val + 1
  true
}

///|
/// One request through the app with a given verb.
async fn r2_request(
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
/// A rejected guard on the requested verb is evaluated once for a 404.
async test "a guarded route's guard runs once on the 404 path" {
  let calls = @ref.Ref(0)
  let deny : &Guard = CountingDenyGuard::{ calls, }
  let app = App::new()
  let app = app.route(@http.Method::Get, "/x", _ => Response::text("x"), guards=[
    deny,
  ]) catch {
    _ => fail("route")
  }
  let res = r2_request(app, @http.Method::Get, "/x")
  assert_eq(res.inner().status().code, 404)
  assert_eq(calls.val, 1, msg="guard ran \{calls.val} times on a 404")
}

///|
/// A rejected guard on another verb is evaluated once for a 405, and the
/// requested verb's already-rejected route is not re-evaluated.
async test "guards run once on the 405 path" {
  let get_calls = @ref.Ref(0)
  let post_calls = @ref.Ref(0)
  let deny : &Guard = CountingDenyGuard::{ calls: get_calls, }
  let allow : &Guard = CountingAllowGuard::{ calls: post_calls, }
  let app = App::new()
  let app = app.route(@http.Method::Get, "/x", _ => Response::text("g"), guards=[
    deny,
  ]) catch {
    _ => fail("get")
  }
  let app = app.route(@http.Method::Post, "/x", _ => Response::text("p"), guards=[
    allow,
  ]) catch {
    _ => fail("post")
  }
  let res = r2_request(app, @http.Method::Get, "/x")
  // The POST route is the reason the path exists; the GET route's guard
  // rejected it, so the answer is 405 for POST (plus the implicit methods).
  assert_eq(res.inner().status().code, 405)
  assert_eq(get_calls.val, 1, msg="GET guard ran \{get_calls.val} times")
  assert_eq(post_calls.val, 1, msg="POST guard ran \{post_calls.val} times")
  let allow_list = res.inner().headers().get("allow").unwrap_or("")
  assert_true(allow_list.contains("POST"), msg=allow_list)
  assert_false(allow_list.contains("GET"), msg=allow_list)
}

///|
/// A dynamic route rejected by its guard is not re-matched for 405 detection.
async test "a rejected dynamic route contributes no Allow entry" {
  let calls = @ref.Ref(0)
  let deny : &Guard = CountingDenyGuard::{ calls, }
  let app = App::new()
  let app = app.route(@http.Method::Get, "/u/{id}", _ => Response::text("g"), guards=[
    deny,
  ]) catch {
    _ => fail("get")
  }
  let res = r2_request(app, @http.Method::Get, "/u/1")
  assert_eq(res.inner().status().code, 404)
  assert_eq(calls.val, 1, msg="guard ran \{calls.val} times")
}
