///|
/// The producer rule is shared by the three drivers, so it is tested on its
/// own: a socket-free unit test is the only way to cover every verb/status
/// pair, and the HTTP/3 driver has no test path at all.
test "a GET runs a producer on a body-bearing status" {
  assert_true(should_run_producer(@http.Method::Get, @http.Status::of(200)))
  assert_true(should_run_producer(@http.Method::Get, @http.Status::of(206)))
}

///|
/// A `HEAD` response describes the body a `GET` would return; the body itself
/// is not sent (RFC 9110 §9.3.2).
test "a HEAD never runs a producer" {
  assert_false(should_run_producer(@http.Method::Head, @http.Status::of(200)))
  assert_false(should_run_producer(@http.Method::Head, @http.Status::of(206)))
}

///|
/// A bodyless status has no body to produce (RFC 9110 §8.6).
test "a bodyless status never runs a producer" {
  assert_false(should_run_producer(@http.Method::Get, @http.Status::of(204)))
  assert_false(should_run_producer(@http.Method::Get, @http.Status::of(304)))
  assert_false(should_run_producer(@http.Method::Get, @http.Status::of(100)))
}

///|
/// The rule is about the response, not the request: a `POST` that answers
/// `200` still produces its body.
test "any other verb produces a body on a body-bearing status" {
  assert_true(should_run_producer(@http.Method::Post, @http.Status::of(200)))
  assert_true(should_run_producer(@http.Method::Put, @http.Status::of(201)))
  assert_true(should_run_producer(@http.Method::Delete, @http.Status::of(200)))
}
