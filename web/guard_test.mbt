///|
async test "guard combinators" {
  let h = @http.Headers::new()
  h.add("X-A", "1")
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  let g1 : &Guard = MethodGuard(Get)
  let g2 : &Guard = HeaderGuard::new("X-Missing")
  assert_true(evaluate(Any, [g1, g2], req))
  assert_false(evaluate(All, [g1, g2], req))
  assert_false(evaluate(Not, [g1], req))
  assert_true(evaluate(Not, [g2], req))
}

///|
async test "host guard" {
  let h = @http.Headers::new()
  h.add("Host", "example.com:8443")
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
  assert_true(Guard::check(HostGuard::{ host: "example.com", }, req))
  assert_false(Guard::check(HostGuard::{ host: "evil.com", }, req))
}

///|
/// The host guard compares host identities, not the raw field.
fn host_request(host : String) -> Request {
  let h = @http.Headers::new()
  h.add("Host", host)
  Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=h,
      body=b"",
    ),
    [],
  )
}

///|
async test "host guard ignores case, port, and one trailing dot" {
  let req = host_request("Example.COM:8443")
  assert_true(Guard::check(HostGuard::{ host: "example.com", }, req))
  assert_true(Guard::check(HostGuard::{ host: "EXAMPLE.COM", }, req))
  assert_false(Guard::check(HostGuard::{ host: "other.com", }, req))
  let dotted = host_request("example.com.")
  assert_true(Guard::check(HostGuard::{ host: "example.com", }, dotted))
  let plain = host_request("example.com")
  assert_true(Guard::check(HostGuard::{ host: "example.com.", }, plain))
}

///|
async test "host guard keeps an IPv6 literal in brackets" {
  let req = host_request("[::1]:8443")
  assert_true(Guard::check(HostGuard::{ host: "[::1]", }, req))
  // The brackets are part of the identity: the bare address is not the same
  // host.
  assert_false(Guard::check(HostGuard::{ host: "::1", }, req))
}

///|
async test "host guard rejects a request without a usable host" {
  let empty = @http.Headers::new()
  let req = Request::new(
    @http.Request::new(
      verb=Get,
      target="/",
      version=@http.Http11,
      headers=empty,
      body=b"",
    ),
    [],
  )
  assert_false(Guard::check(HostGuard::{ host: "example.com", }, req))
  let bad = host_request("user@example.com")
  assert_false(Guard::check(HostGuard::{ host: "example.com", }, bad))
  assert_false(Guard::check(HostGuard::{ host: "user@example.com", }, bad))
}
