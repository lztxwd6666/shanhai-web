///|
/// With two same-named cookies, csrf and session must read the same one: the
/// first (RFC 6265 §5.4). They disagreed before — session took the first, csrf
/// the last — which is the setup a cookie-tossing attack needs, because an
/// attacker's injected cookie could satisfy CSRF while the session used
/// another value.
///
/// The check here is behavioural: a POST whose header token matches the *first*
/// cookie passes, and one whose token matches the *second* cookie is rejected.
async test "csrf reads the first same-named cookie" {
  let layer = csrf(config=CsrfConfig::default())
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.csrf=first; shanhai.csrf=second")
  h.add("X-CSRF-Token", "first")
  let inner = @http.Request::new(
    verb=Post,
    target="/submit",
    version=@http.Http11,
    headers=h,
    body=b"",
  )
  let req = @web.Request::new(inner, [])
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 200)
}

///|
/// And the token matching only the second cookie is rejected, which proves the
/// first value is the one being compared.
async test "a token matching only the later cookie is rejected" {
  let layer = csrf(config=CsrfConfig::default())
  let h = @http.Headers::new()
  h.add("Cookie", "shanhai.csrf=first; shanhai.csrf=second")
  h.add("X-CSRF-Token", "second")
  let inner = @http.Request::new(
    verb=Post,
    target="/submit",
    version=@http.Http11,
    headers=h,
    body=b"",
  )
  let req = @web.Request::new(inner, [])
  let next = @web.Service::new("ok", _r => @web.Response::text("ok"))
  let res = (layer.func)(req, next)
  assert_eq(res.inner().status().code, 403)
}
