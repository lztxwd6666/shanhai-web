///|
test "WebSocket client opening interoperates with the server handshake" {
  let opening = build_client_opening(
    authority="catalog.example:8080",
    target="/events/books?tag=science%20fiction&order=title",
  )
  guard @http.parse_head(opening.wire[:], limits=@http.default_limits)
    is Complete(request, used) else {
    fail("expected complete opening request")
  }
  assert_eq(used, opening.wire.length())
  assert_eq(request.verb(), @http.Get)
  assert_eq(request.header("host"), Some("catalog.example:8080"))
  assert_eq(request.target(), "/events/books?tag=science%20fiction&order=title")
  assert_eq(request.header("sec-websocket-extensions"), None)
  assert_eq(request.header("sec-websocket-protocol"), None)
  let web = @web.Request::new(request, [])
  let nonce = validate(web)
  assert_eq(nonce, opening.key)
  assert_eq(@base64.decode(nonce).length(), 16)
  let response = upgrade_response(web, nonce)
  let out = @buffer.Buffer()
  @http.encode_response(out, response.inner(), Http11, Get)
  guard @http.parse_response_head(out.to_bytes()[:]) is Complete(head, _) else {
    fail("expected switching protocols")
  }
  assert_eq(validate_client_handshake(head, opening.key), None)
}
