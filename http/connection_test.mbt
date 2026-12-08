///|
/// `Connection` is a list field: a message may carry it more than once, and the
/// options combine. Reading only the first field misses a `close` in a later
/// one, keeping a connection the peer asked to close (RFC 9110 §5.3).

///|
test "close in any Connection field wins" {
  let h = Headers::new()
  h.add("Connection", "keep-alive")
  h.add("Connection", "close")
  let req = Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  assert_true(req.wants_close())
}

///|
test "keep-alive in any field does not override a close elsewhere" {
  let h = Headers::new()
  h.add("Connection", "close")
  h.add("Connection", "keep-alive")
  let req = Request::new(
    verb=Get,
    target="/",
    version=Http11,
    headers=h,
    body=b"",
  )
  assert_true(req.wants_close())
}
