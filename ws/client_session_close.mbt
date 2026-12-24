///|
/// Send normal Close 1000 and wait for the peer's Close within the deadline.
/// A verified TLS session also shuts down TLS before freeing the connection.
/// A session already closed by the peer or aborted is left alone.
pub async fn ClientSession::close(
  self : ClientSession,
) -> Unit raise ClientSessionError {
  if self.closed {
    return
  }
  self.send_close_and_wait(b"\x03\xe8")
}

///|
async fn ClientSession::send_close_and_wait(
  self : ClientSession,
  payload : Bytes,
) -> Unit raise ClientSessionError {
  self.operation(async fn() {
    self.write_frame(Close, payload)
    for _ in 0..<client_frame_limit {
      let frame = self.read_frame()
      match frame.opcode {
        Close => {
          self.accept_close(frame.payload, echo=false)
          return
        }
        Ping => self.write_frame(Pong, frame.payload)
        _ => () // Discard pending application data during normal close.
      }
    }
    raise ClientSessionError::MessageLimit
  })
}

///|
/// Send Close 1000 (normal), 1001 (going away), 1003 (unsupported data),
/// 1008 (policy), 1009 (message too big), or 3000–4999. The reason is
/// at most 123 UTF-8 bytes. Wait for the peer's reply as in close.
/// InvalidClose does not start a close operation. Already closed sessions
/// are left alone; use peer_close to read what the peer actually sent.
pub async fn ClientSession::close_with(
  self : ClientSession,
  code~ : Int32,
  reason~ : StringView,
) -> Unit raise ClientSessionError {
  if self.closed {
    return
  }
  guard self.active is None else { raise Busy }
  self.send_close_and_wait(client_close_with_payload(code, reason))
}

///|
fn client_close_with_payload(
  code : Int32,
  reason : StringView,
) -> Bytes raise ClientSessionError {
  guard code is (1000 | 1001 | 1003 | 1008 | 1009 | 3000..<=4999) else {
    raise InvalidClose
  }
  guard reason.length() <= 123 else { raise InvalidClose }
  // A StringView may end in the middle of a UTF-16 surrogate pair.
  // utf8.encode is infallible only for a complete sequence of scalars.
  let mut needs_trail = false
  for unit in reason.code_units() {
    guard unit.is_trailing_surrogate() == needs_trail else {
      raise InvalidClose
    }
    needs_trail = unit.is_leading_surrogate()
  }
  guard !needs_trail else { raise InvalidClose }
  let utf8 = @utf8.encode(reason)
  guard utf8.length() <= 123 else { raise InvalidClose }
  let out = @buffer.Buffer()
  out.write_bytesview(close_payload(code)[:])
  out.write_bytesview(utf8[:])
  out.to_bytes()
}

///|
test "client close_with encodes the chosen code and bounded UTF-8 reason" {
  let payload = client_close_with_payload(4001, "catalog complete: 書架")
  assert_eq(payload, b"\x0f\xa1catalog complete: \xe6\x9b\xb8\xe6\x9e\xb6")
  assert_eq(client_close_with_payload(1001, ""), b"\x03\xe9")
  assert_eq(client_close_with_payload(1003, "text only"), b"\x03\xebtext only")
  let boundary = "書".repeat(41)
  assert_eq(client_close_with_payload(1000, boundary).length(), 125)
  let scalar = "🍵"
  assert_eq(
    client_close_with_payload(4001, scalar),
    b"\x0f\xa1\xf0\x9f\x8d\xb5",
  )
  for
    (code, reason) in [
      (1002, ""[:]),
      (1004, ""[:]),
      (1005, ""[:]),
      (1006, ""[:]),
      (1015, ""[:]),
      (65536 + 4001, ""[:]),
      (4001, (boundary + "a")[:]),
    ] {
    assert_true(
      (Ok(client_close_with_payload(code, reason)) catch { err => Err(err) })
      is Err(ClientSessionError::InvalidClose),
    )
  }
}

///|
test "client close_with accepts application policy and size decisions" {
  assert_eq(client_close_with_payload(1008, "topic"), b"\x03\xf0topic")
  assert_eq(client_close_with_payload(1009, "size"), b"\x03\xf1size")
  for code in [1007, 1010, 1011, 2999, 5000] {
    assert_true(
      (Ok(client_close_with_payload(code, "")) catch { err => Err(err) })
      is Err(ClientSessionError::InvalidClose),
    )
  }
}
