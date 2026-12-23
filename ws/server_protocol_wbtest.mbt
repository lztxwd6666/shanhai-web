///|
test "server protocol policy prefers its ordered list across offer fields" {
  assert_eq(
    select_server_protocol(["catalog.v1", "catalog.v2"], [
      "catalog.v2, reports.v1", "catalog.v1",
    ]),
    Some("catalog.v1"),
  )
  assert_eq(select_server_protocol(["Catalog.v1"], ["catalog.v1"]), None)
  assert_eq(select_server_protocol(["catalog.v1"], []), None)
}

///|
test "default accept never labels a valid offered protocol" {
  let headers = @http.Headers::new()
  headers.add("Sec-WebSocket-Protocol", "catalog.v1")
  let request = upgrade_req(headers, Get)
  let response = accept(request, "dGhlIHNhbXBsZSBub25jZQ==", fn(_) {  })
  assert_eq(response.inner().headers().get("sec-websocket-protocol"), None)
}

///|
test "explicit protocol policy leaves no header when valid choices do not overlap" {
  let headers = @http.Headers::new()
  headers.add("Sec-WebSocket-Protocol", "reports.v1")
  let request = upgrade_req(headers, Get)
  let response = accept_with_protocols(
    request,
    "dGhlIHNhbXBsZSBub25jZQ==",
    supported=["catalog.v1"],
    fn(_, _) {  },
  )
  assert_eq(response.inner().headers().get("sec-websocket-protocol"), None)
}
