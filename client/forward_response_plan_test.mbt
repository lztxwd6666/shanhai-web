///|
fn forward_delivery_head(
  wire : BytesView,
) -> @http.ResponseHead raise @http.ParseError {
  match @http.parse_response_head(wire) {
    Complete(head, _) => head
    Incomplete => raise @http.ParseError::UnexpectedEof
  }
}

///|
test "ordinary informational response waits for a final head for GET and HEAD" {
  let head = forward_delivery_head(
    b"HTTP/1.1 103 Early Hints\r\nLink: </catalog.css>; rel=preload\r\n\r\n",
  )
  assert_eq(
    plan_http_forward_response(Get, head, max_body_bytes=0L),
    AwaitFinal,
  )
  assert_eq(
    plan_http_forward_response(Head, head, max_body_bytes=0L),
    AwaitFinal,
  )
}

///|
test "HEAD and bodyless final statuses do not spend the representation length" {
  let head = forward_delivery_head(
    b"HTTP/1.1 200 OK\r\nContent-Length: 42\r\n\r\n",
  )
  let not_modified = forward_delivery_head(
    b"HTTP/1.1 304 Not Modified\r\nContent-Length: 42\r\n\r\n",
  )
  let no_content = forward_delivery_head(b"HTTP/1.1 204 No Content\r\n\r\n")
  assert_eq(plan_http_forward_response(Head, head, max_body_bytes=0L), NoBody)
  assert_eq(
    plan_http_forward_response(Get, not_modified, max_body_bytes=0L),
    NoBody,
  )
  assert_eq(
    plan_http_forward_response(Get, no_content, max_body_bytes=0L),
    NoBody,
  )
}

///|
test "fixed GET response is planned at the cap and rejected above it" {
  let head = forward_delivery_head(
    b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n",
  )
  assert_eq(
    plan_http_forward_response(Get, head, max_body_bytes=5L),
    FixedLength(5L),
  )
  let result = try {
    ignore(plan_http_forward_response(Get, head, max_body_bytes=4L))
    false
  } catch {
    HttpForwardResponseError::BodyLimitExceeded(limit~, declared~) =>
      limit == 4L && declared == 5L
    _ => false
  }
  assert_true(result)
}

///|
test "205 needs supported framing even though it has no content" {
  let head = forward_delivery_head(
    b"HTTP/1.1 205 Reset Content\r\nContent-Length: 0\r\n\r\n",
  )
  assert_eq(plan_http_forward_response(Get, head, max_body_bytes=0L), NoBody)
  let close_delimited = forward_delivery_head(
    b"HTTP/1.0 205 Reset Content\r\n\r\n",
  )
  let rejected = try {
    ignore(plan_http_forward_response(Get, close_delimited, max_body_bytes=0L))
    false
  } catch {
    HttpForwardResponseError::UnsupportedFraming(@http.CloseDelimited) => true
    _ => false
  }
  assert_true(rejected)
}

///|
test "ordinary chunked and close-delimited responses are outside this slice" {
  let chunked = forward_delivery_head(
    b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n",
  )
  let close_delimited = forward_delivery_head(b"HTTP/1.0 200 OK\r\n\r\n")
  let result = try {
    ignore(plan_http_forward_response(Get, chunked, max_body_bytes=50L))
    false
  } catch {
    HttpForwardResponseError::UnsupportedFraming(@http.Chunked) => true
    _ => false
  }
  assert_true(result)
  let result = try {
    ignore(plan_http_forward_response(Get, close_delimited, max_body_bytes=50L))
    false
  } catch {
    HttpForwardResponseError::UnsupportedFraming(@http.CloseDelimited) => true
    _ => false
  }
  assert_true(result)
}
