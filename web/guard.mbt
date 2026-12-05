///|
/// A route guard: a predicate over a request that decides whether the route
/// may handle it.
///
/// Guards run after path matching, before the handler, exactly as in actix-web.
/// A failed guard behaves like a non-match: if no other route matches, the
/// request is a 404 (or 405 when a methodless route matched the path).
pub(open) trait Guard {
  fn check(self : Self, req : Request) -> Bool
}

///|
/// A guard that accepts only one HTTP method.
pub(all) struct MethodGuard(@http.Method)

///|
pub impl Guard for MethodGuard with fn check(self, req) {
  req.verb() == self.0
}

///|
/// A guard that requires a header to be present, optionally with an exact value.
pub(all) struct HeaderGuard {
  name : String
  value : String?
}

///|
pub fn HeaderGuard::new(name : String, value? : String) -> HeaderGuard {
  { name, value, }
}

///|
pub impl Guard for HeaderGuard with fn check(self, req) {
  match req.header(self.name) {
    None => false
    Some(actual) =>
      match self.value {
        None => true
        Some(expected) => actual == expected
      }
  }
}

///|
/// A guard that matches on the `Host` header (with or without a port).
pub(all) struct HostGuard {
  host : String
}

///|
pub impl Guard for HostGuard with fn check(self, req) {
  match req.header("host") {
    Some(actual) =>
      if actual == self.host {
        true
      } else {
        // Strip a port from `host:port`.
        match actual.find(":") {
          Some(i) => actual[:i] == self.host
          None => false
        }
      }
    None => false
  }
}

///|
/// Logical composition of guards.
///
/// `Any([g1, g2])` accepts when any guard accepts; `All([...])` when every
/// guard does; `Not(g)` inverts. The array form exists because MoonBit has no
/// variadic generics.
pub(all) enum Combinator {
  Any
  All
  Not
}

///|
/// Evaluate a guard combinator against a request.
pub fn evaluate(
  kind : Combinator,
  guards : Array[&Guard],
  req : Request,
) -> Bool {
  match kind {
    Any => {
      for g in guards {
        if g.check(req) {
          return true
        }
      }
      false
    }
    All => {
      for g in guards {
        if !g.check(req) {
          return false
        }
      }
      true
    }
    Not => if guards.length() == 1 { !guards[0].check(req) } else { false }
  }
}

///|
test "method guard" {
  let h = @http.Headers::new()
  let inner = @http.Request::new(
    verb=Post,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [])
  assert_true(Guard::check(MethodGuard(Post), req))
  assert_false(Guard::check(MethodGuard(Get), req))
}

///|
test "header guard" {
  let h = @http.Headers::new()
  h.add("X-Secret", "s3")
  let inner = @http.Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [])
  assert_true(Guard::check(HeaderGuard::new("x-secret"), req))
  assert_true(Guard::check(HeaderGuard::new("X-Secret", value="s3"), req))
  assert_false(Guard::check(HeaderGuard::new("X-Secret", value="nope"), req))
  assert_false(Guard::check(HeaderGuard::new("X-Missing"), req))
}

///|
test "host guard" {
  let h = @http.Headers::new()
  h.add("Host", "example.com:8080")
  let inner = @http.Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  let req = Request::new(inner, [])
  assert_true(Guard::check(HostGuard::{ host: "example.com", }, req))
  assert_false(Guard::check(HostGuard::{ host: "other.com", }, req))
}
