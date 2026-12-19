///|
test "WebSocket client helpers remain extension-free complete-frame primitives" {
  // Fragmented, compressed, binary and control server frames are outside the
  // helper boundary; callers must not mistake decode_client_text for a session.
  for
    wire in [
      b"\x01\x02hi", // fragmented text (FIN=0)
       b"\xc1\x02hi", // compressed text (RSV1)
       b"\x82\x02hi", // binary
       b"\x89\x00", // Ping control frame
    ] {
    let rejected = try {
      ignore(decode_client_text(wire[:]))
      false
    } catch {
      ClientTextDecodeError::NotCompleteText => true
      _ => false
    }
    assert_true(rejected)
  }
  let bad_mask = try {
    ignore(encode_client_text("hi", mask=b"\x00\x01"))
    false
  } catch {
    ClientTextError::InvalidMaskLength(2) => true
    _ => false
  }
  assert_true(bad_mask)
}

///|
fn ws_handshake_outcome(
  input : Bytes,
  key : StringView,
  offered_protocols~ : Array[String] = [],
) -> ClientHandshakeError? {
  let parsed = @http.parse_response_head(input[:]) catch { _ => return None }
  guard parsed is Complete(head, _) else { return None }
  try {
    ignore(validate_client_handshake(head, key, offered_protocols~))
    None
  } catch {
    error => Some(error)
  }
}

///|
test "WebSocket client handshake rejects extensions and every mismatched upgrade field" {
  let key = "dGhlIHNhbXBsZSBub25jZQ=="
  let valid = b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n"
  assert_true(ws_handshake_outcome(valid, key) is None)
  assert_true(
    ws_handshake_outcome(
      b"HTTP/1.0 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n",
      key,
    )
    is Some(ClientHandshakeError::HttpVersion),
  )
  assert_true(
    ws_handshake_outcome(
      b"HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n",
      key,
    )
    is Some(ClientHandshakeError::MissingUpgrade),
  )
  assert_true(
    ws_handshake_outcome(
      b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: keep-alive\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n",
      key,
    )
    is Some(ClientHandshakeError::MissingConnectionUpgrade),
  )
  assert_true(
    ws_handshake_outcome(
      b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: AAAAAAAAAAAAAAAAAAAAAAAAAAA=\r\n\r\n",
      key,
    )
    is Some(ClientHandshakeError::AcceptMismatch),
  )
  // A server-negotiated extension is refused explicitly instead of being
  // silently ignored by an extension-free helper.
  assert_true(
    ws_handshake_outcome(
      b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\nSec-WebSocket-Extensions: permessage-deflate\r\n\r\n",
      key,
    )
    is Some(ClientHandshakeError::UnsupportedExtensions),
  )
  assert_true(
    ws_handshake_outcome(
      b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\nSec-WebSocket-Protocol: other\r\n\r\n",
      key,
      offered_protocols=["chat"],
    )
    is Some(ClientHandshakeError::UnofferedSubprotocol),
  )
}

///|
test "WebSocket client opening rejects malformed authorities and targets" {
  let bad_authority = try {
    ignore(build_client_opening(authority="bad host", target="/"))
    None
  } catch {
    error => Some(error)
  }
  assert_true(bad_authority is Some(ClientOpeningError::InvalidAuthority))
  for target in ["relative", "/a b", "/bad%zz", "/split\r\nX: y"] {
    let bad_target = try {
      ignore(build_client_opening(authority="catalog.example", target~))
      None
    } catch {
      error => Some(error)
    }
    assert_true(bad_target is Some(ClientOpeningError::InvalidTarget))
  }
}

///|
test "WebSocket client text decode reports invalid UTF-8, masking, and size limits explicitly" {
  let invalid_utf8 = try {
    ignore(decode_client_text(b"\x81\x02\xff\xfe"))
    false
  } catch {
    ClientTextDecodeError::InvalidUtf8 => true
    _ => false
  }
  assert_true(invalid_utf8)
  let masked_server = try {
    ignore(decode_client_text(b"\x81\x85\x01\x02\x03\x04hello"))
    false
  } catch {
    ClientTextDecodeError::Frame(FrameError::MaskingMismatch) => true
    _ => false
  }
  assert_true(masked_server)
  let oversized = try {
    ignore(decode_client_text(b"\x81\x7f\x00\x00\x00\x00\x00\x01\x00\x01"))
    false
  } catch {
    ClientTextDecodeError::Frame(FrameError::TooLarge(..)) => true
    _ => false
  }
  assert_true(oversized)
}

///|
async test "WebSocket opening exchange refuses negotiated extensions without retrying" {
  let mut writes = 0
  let mut reads = 0
  let mut response : Bytes = b""
  let outcome = try {
    ignore(
      exchange_client_opening(
        authority="catalog.example:8080",
        target="/events",
        timeout_ms=1000,
        write=wire => {
          writes += 1
          guard @http.parse_head(wire[:], limits=@http.default_limits)
            is Complete(request, _) else {
            fail("expected an opening request")
          }
          let key = match request.header("sec-websocket-key") {
            Some(key) => key
            None => fail("missing Sec-WebSocket-Key")
          }
          response = @utf8.encode(
            "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Extensions: permessage-deflate\r\nSec-WebSocket-Accept: " +
            accept_key(key) +
            "\r\n\r\n",
          )
        },
        read=_ => {
          reads += 1
          Some(response)
        },
      ),
    )
    None
  } catch {
    error => Some(error)
  }
  assert_true(
    outcome
    is Some(
      ClientOpeningExchangeError::Handshake(
        ClientHandshakeError::UnsupportedExtensions,
      ),
    ),
  )
  assert_eq(writes, 1)
  assert_eq(reads, 1)
}

///|
async test "WebSocket opening exchange rejects bad deadlines, EOF, and invalid reads" {
  let mut writes = 0
  let mut reads = 0
  let invalid_deadline = try {
    ignore(
      exchange_client_opening(
        authority="catalog.example",
        target="/",
        timeout_ms=0,
        write=_ => writes += 1,
        read=_ => {
          reads += 1
          None
        },
      ),
    )
    None
  } catch {
    error => Some(error)
  }
  assert_true(
    invalid_deadline is Some(ClientOpeningExchangeError::InvalidDeadline),
  )
  assert_eq(writes, 0)
  assert_eq(reads, 0)
  let eof = try {
    ignore(
      exchange_client_opening(
        authority="catalog.example",
        target="/",
        timeout_ms=1000,
        write=_ => writes += 1,
        read=_ => {
          reads += 1
          None
        },
      ),
    )
    None
  } catch {
    error => Some(error)
  }
  assert_true(eof is Some(ClientOpeningExchangeError::UnexpectedEof))
  assert_eq(writes, 1)
  assert_eq(reads, 1)
  let empty_read = try {
    ignore(
      exchange_client_opening(
        authority="catalog.example",
        target="/",
        timeout_ms=1000,
        write=_ => (),
        read=_ => Some(b""),
      ),
    )
    None
  } catch {
    error => Some(error)
  }
  assert_true(empty_read is Some(ClientOpeningExchangeError::InvalidReadSize))
  let bad_authority = try {
    ignore(
      exchange_client_opening(
        authority="bad host",
        target="/",
        timeout_ms=1000,
        write=_ => (),
        read=_ => None,
      ),
    )
    None
  } catch {
    error => Some(error)
  }
  assert_true(
    bad_authority
    is Some(
      ClientOpeningExchangeError::Build(ClientOpeningError::InvalidAuthority),
    ),
  )
}
