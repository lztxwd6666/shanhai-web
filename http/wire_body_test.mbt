///|
/// The shared wire-body rule: what actually belongs in a message body. Both
/// the HTTP/1.x serializer and the HTTP/2 driver call `wire_body`, so a rule
/// tested here holds for every protocol.
test "wire_body is empty for HEAD but keeps the value's length" {
  let res = Response::builder(200).with_text("body")
  assert_eq(res.wire_body(Head).length(), 0)
  // The value still carries the GET body so Content-Length can be derived.
  assert_eq(res.body().bytes_of().length(), 4)
}

///|
test "wire_body is empty for every bodyless status" {
  for code in [100, 101, 204, 304] {
    let res = Response::builder(code).with_text("body")
    assert_eq(res.wire_body(Get).length(), 0, msg=code.to_string())
  }
}

///|
test "wire_body returns the body for an ordinary response" {
  let res = Response::builder(200).with_text("hi")
  assert_eq(@utf8.decode_lossy(res.wire_body(Get)), "hi")
}
