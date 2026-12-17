///|
/// The buffered JSON route from docs/EXTRACTORS.md.
fn negotiated_counter(on_dispatch~ : () -> Unit = () => ()) -> @web.App {
  @web.App::new().try_post(
    "/counter",
    req => {
      on_dispatch()
      let media = req
        .header("Content-Type")
        .unwrap_or("")
        .split(";")
        .next()
        .unwrap_or("")
      if !@http.ascii_eq_ignore_case(
          @http.trim_field_ows(media),
          "application/json",
        ) {
        raise @web.HttpError::Status(
          code=415,
          message="expected application/json",
        )
      }
      if req.negotiate_media_type(["application/json"]) is None {
        return @web.Response::text("no acceptable response")
          .status(406)
          .vary("Accept")
      }
      let count : Int32 = req.json()
      @web.Response::json(count).vary("Accept")
    },
    body_limit=8L,
  )
}

///|
/// Exercise the HTTP/1.1 driver without opening a listener.
async fn counter_response(
  body : Bytes,
  content_type~ : String? = Some("application/json"),
  accept~ : String? = None,
  on_dispatch~ : () -> Unit = () => (),
) -> String {
  let input = StringBuilder()
  input.write_string(
    "POST /counter HTTP/1.1\r\nHost: a\r\nConnection: close\r\n",
  )
  input.write_string("Content-Length: \{body.length()}\r\n")
  if content_type is Some(value) {
    input.write_string("Content-Type: \{value}\r\n")
  }
  if accept is Some(value) {
    input.write_string("Accept: \{value}\r\n")
  }
  input.write_string("\r\n")
  let io = @server.ScriptedTransport::new(
    @utf8.encode(input.to_string()) + body,
  )
  @server.serve_connection(
    negotiated_counter(on_dispatch~),
    @server.Connection::new(io),
    @server.Config::new(),
  )
  @utf8.decode_lossy(io.written())
}

///|
async test "counter separates submitted Content-Type from the response Accept" {
  let wrong_type = counter_response(b"7", content_type=Some("text/plain"))
  assert_true(wrong_type.has_prefix("HTTP/1.1 415 "), msg=wrong_type)
  let no_type = counter_response(b"7", content_type=None)
  assert_true(no_type.has_prefix("HTTP/1.1 415 "), msg=no_type)
  let no_offer = counter_response(b"7", accept=Some("text/plain"))
  assert_true(no_offer.has_prefix("HTTP/1.1 406 "), msg=no_offer)
  assert_true(no_offer.contains("\r\nVary: Accept\r\n"), msg=no_offer)
  let default_offer = counter_response(
    b"12345678",
    content_type=Some("Application/JSON; charset=utf-8"),
  )
  assert_true(default_offer.has_prefix("HTTP/1.1 200 "), msg=default_offer)
  assert_true(default_offer.contains("\r\nVary: Accept\r\n"), msg=default_offer)
  assert_true(default_offer.has_suffix("\r\n\r\n12345678"), msg=default_offer)
}

///|
async test "counter keeps route limits separate from JSON syntax and shape errors" {
  for body in [b"{", b"\"seven\""] {
    let response = counter_response(body, accept=Some("application/json"))
    assert_true(response.has_prefix("HTTP/1.1 400 "), msg=response)
  }
  let above_limit = counter_response(
    b"123456789",
    content_type=Some("text/plain"),
    accept=Some("text/plain"),
  )
  assert_true(above_limit.has_prefix("HTTP/1.1 413 "), msg=above_limit)
}

///|
async test "counter rejects the same malformed input at the correct layer" {
  let mut dispatched = 0
  let on_dispatch = () => dispatched = dispatched + 1
  let oversized = counter_response(
    b"{        ",
    content_type=Some("text/plain"),
    on_dispatch~,
  )
  assert_true(oversized.has_prefix("HTTP/1.1 413 "), msg=oversized)
  assert_eq(dispatched, 0)
  let wrong_type = counter_response(
    b"{",
    content_type=Some("text/plain"),
    on_dispatch~,
  )
  assert_true(wrong_type.has_prefix("HTTP/1.1 415 "), msg=wrong_type)
  assert_eq(dispatched, 1)
  let decode_error = counter_response(b"{", on_dispatch~)
  assert_true(decode_error.has_prefix("HTTP/1.1 400 "), msg=decode_error)
  assert_eq(dispatched, 2)
}
