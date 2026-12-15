///|
fn deflate_offer(fields : Array[String]) -> PerMessageDeflate? {
  let headers = @http.Headers::new()
  for field in fields {
    headers.add("Sec-WebSocket-Extensions", field)
  }
  negotiate(
    @web.Request::new(
      @http.Request::new(
        verb=Get,
        target="/chat",
        version=Http11,
        headers~,
        body=b"",
      ),
      [],
    ),
  )
}

///|
test "stateless inflater negotiates a fresh client window on every message" {
  for
    offer in [
      "permessage-deflate", "permessage-deflate; client_max_window_bits", "permessage-deflate; client_no_context_takeover",
      "permessage-deflate; client_max_window_bits = \"12\"",
    ] {
    guard deflate_offer([offer]) is Some(config) else {
      fail("expected supported offer: " + offer)
    }
    assert_eq(
      accept_header(config),
      "permessage-deflate; server_no_context_takeover; client_no_context_takeover",
    )
  }
}

///|
test "unsupported deflate offer falls back to a later compatible one" {
  let limited = "permessage-deflate; server_max_window_bits=10"
  let standard = "permessage-deflate; client_max_window_bits=12"
  assert_eq(deflate_offer([limited]), None)
  assert_true(deflate_offer([limited, standard]) is Some(_))
  assert_true(deflate_offer([limited + ", " + standard]) is Some(_))
}

///|
test "unsupported parameters do not negotiate a different deflate configuration" {
  for
    param in [
      "future_parameter", "client_max_window_bits=16", "client_max_window_bits=08",
      "client_no_context_takeover=1", "server_no_context_takeover; server_no_context_takeover",
      "client_max_window_bits; client_max_window_bits=12",
    ] {
    assert_eq(deflate_offer(["permessage-deflate; " + param]), None)
  }
}
