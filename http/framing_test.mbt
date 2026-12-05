///|
/// Framing ambiguity is the request-smuggling surface. Every case that two
/// hosts could read differently must be rejected, not guessed at.
test "duplicate Content-Length is rejected" {
  let h = Headers::new()
  h.add("Content-Length", "5")
  h.add("Content-Length", "6")
  let r = try {
    ignore(framing_of(h, is_request=true))
    false
  } catch {
    BodyError::ConflictingFraming(_) => true
    _ => fail("wrong error")
  }
  assert_true(r)
}

///|
test "identical duplicate Content-Length is accepted" {
  let h = Headers::new()
  h.add("Content-Length", "5")
  h.add("Content-Length", "5")
  assert_eq(framing_of(h, is_request=true), Framing::Length(5))
}

///|
test "coding list is not silently chunked" {
  let h = Headers::new()
  h.add("Transfer-Encoding", "gzip, chunked")
  let r = try {
    ignore(framing_of(h, is_request=true))
    false
  } catch {
    BodyError::ConflictingFraming(_) => true
    _ => fail("wrong error")
  }
  assert_true(r)
}

///|
test "plain chunked is accepted" {
  let h = Headers::new()
  h.add("Transfer-Encoding", "chunked")
  assert_eq(framing_of(h, is_request=true), Framing::Chunked)
}
