///|
async fn owned_plain_endpoint(port : UInt16, mode : String) -> Unit {
  let target = "/catalog?topic=books"
  let host = if mode == "owned-localhost" { "localhost" } else { "[::1]" }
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
    _ => @ws.ClientSession::connect(host, port~, target~, timeout_ms=2000)
  }
  defer session.abort()
  guard session.recv() is Some(greeting) else { fail("missing plain greeting") }
  assert_eq(greeting.text(), Some("ready"))
  session.send_text("catalog")
  guard session.recv() is Some(reply) else { fail("missing plain reply") }
  assert_eq(reply.text(), Some("catalog ready"))
  session.close_with(code=1000, reason="done")
  guard session.peer_close() is Some(close) else { fail("missing plain Close") }
  assert_eq(close.code, Some(1000))
  assert_eq(close.reason, "done")
  println(
    if mode == "owned-localhost" {
      "verified owned WS localhost greeting, catalog reply and Close"
    } else {
      "verified owned WS IPv6 greeting, catalog reply and Close"
    },
  )
}
