///|
struct CountingGuard {
  calls : @ref.Ref[Int32]
}

///|
pub impl @web.Guard for CountingGuard with fn check(self, req) {
  ignore(req)
  self.calls.val = self.calls.val + 1
  true
}

///|
/// A guard runs exactly once per request.
///
/// The driver resolves the route before reading the body, then dispatches. When
/// dispatch resolved again, every guard (including rate-limit accounting) ran
/// twice per request.
async test "a guard runs once per request" {
  let app = @web.App::new()
  let calls = @ref.Ref(0)
  let gate : &@web.Guard = CountingGuard::{ calls, }
  let app = app.route(@http.Method::Get, "/g", _ => @web.Response::text("ok"), guards=[
    gate,
  ]) catch {
    _ => fail("route")
  }
  let result = drive(app, b"GET /g HTTP/1.1\r\nHost: a\r\n\r\n")
  let output = result.0
  assert_true(@utf8.decode_lossy(output).has_prefix("HTTP/1.1 200 OK"))
  assert_eq(calls.val, 1)
}
