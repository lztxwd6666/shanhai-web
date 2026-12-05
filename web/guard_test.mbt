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
