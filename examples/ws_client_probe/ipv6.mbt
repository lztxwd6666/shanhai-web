///|
async fn owned_ipv6(port : UInt16, mode : String) -> Unit {
  let target = "/catalog?topic=books"
  let session = match mode {
    "owned-ipv6-protocol" =>
      @ws.ClientSession::connect_protocol(
        "[::1]",
        protocol="catalog.v2",
        secure=false,
        port~,
        target~,
        timeout_ms=2000,
      )
    "owned-ipv6-deflate" =>
      @ws.ClientSession::connect_deflate(
        "[::1]",
        secure=false,
        port~,
        target~,
        timeout_ms=2000,
      )
    _ => @ws.ClientSession::connect("[::1]", port~, target~, timeout_ms=2000)
  }
  defer session.abort()
  guard session.recv() is Some(greeting) else { fail("missing IPv6 greeting") }
  assert_eq(greeting.text(), Some("ready"))
  session.send_text("catalog")
  guard session.recv() is Some(reply) else { fail("missing IPv6 reply") }
  assert_eq(reply.text(), Some("catalog ready"))
  session.close_with(code=1000, reason="done")
  guard session.peer_close() is Some(close) else { fail("missing IPv6 Close") }
  assert_eq(close.code, Some(1000))
  assert_eq(close.reason, "done")
  println("verified owned WS IPv6 greeting, catalog reply and Close")
}
