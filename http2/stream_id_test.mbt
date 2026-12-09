///|
/// RFC 9113 §5.1.1: a client-initiated stream id must be odd and increase.
/// A server may also receive 0 or an even (server-initiated) id only in
/// response to its own PUSH_PROMISE, which this server never sends. Either is a
/// connection error, PROTOCOL_ERROR — not a stream to open.

///|
fn stream_id_headers(stream_id : Int32) -> Bytes {
  let out = @buffer.Buffer()
  encode_frame(
    out,
    FrameType::Headers,
    flag_end_headers() | flag_end_stream(),
    stream_id,
    encode_fields([
      Field::{ name: ":method", value: "GET", },
      Field::{ name: ":scheme", value: "http", },
      Field::{ name: ":path", value: "/", },
      Field::{ name: ":authority", value: "a", },
    ]),
  )
  out.to_bytes()
}

///|
fn stream_id_preface() -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(client_preface())
  encode_frame(out, FrameType::Settings, 0, 0, encode_settings([]))
  out.to_bytes()
}

///|
/// Feed a HEADERS frame on `stream_id` after the preface and SETTINGS, and
/// report the raised error as its code, or `None` if it opened a stream.
fn stream_id_outcome(stream_id : Int32) -> Int32? {
  let conn = Http2Conn::new()
  conn.feed(stream_id_preface())
  let _ = conn.next() catch { _ => return None }
  conn.feed(stream_id_headers(stream_id))
  try {
    let _ = conn.next()
    None
  } catch {
    Http2Error::Connection(code, _) => Some(code)
    Http2Error::Stream(_, code, _) => Some(code)
  }
}

///|
test "an even stream id from the client is a protocol error" {
  // 2 is even: only a server may open it, via PUSH_PROMISE. A client opening
  // it would let the server write a response on a stream it believes it owns.
  assert_eq(stream_id_outcome(2), Some(error_protocol()))
}

///|
test "stream 0 cannot carry a request" {
  // Stream 0 is the connection; it never carries a request. Opening one is a
  // connection error, not a silently created stream.
  assert_eq(stream_id_outcome(0), Some(error_protocol()))
}
