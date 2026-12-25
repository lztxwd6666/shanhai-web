///|
async test "live owned WS Ping preserves ready messages and fragments" {
  guard @env.get_env_var("SHANHAI_WS_OWNED_PING_PORT") is Some(value) else {
    return
  }
  let port = @string.parse_int(value)
  guard port > 0 && port <= 65535 else { fail("invalid owned WS Ping port") }
  let session = ClientSession::connect(
    "127.0.0.1",
    port=port.to_uint16(),
    timeout_ms=2000,
  )
  defer session.abort()
  session.send_text("start")
  guard session.recv() is Some(ready) else { fail("expected readiness") }
  assert_eq(ready.opcode, Text)
  assert_eq(ready.payload, b"armed")
  assert_true(session.ping())
  // Ping has already buffered the complete messages. A cancelled local
  // reader may clean up, but cannot take either message from its next owner.
  assert_cancelled_queued_receive(session)
  session.send_text("finish")
  for payload in [b"queued first", b"queued second", b"green tea"] {
    guard session.recv() is Some(message) else { fail("expected message") }
    assert_eq(message.opcode, Text)
    assert_eq(message.payload, payload)
  }
  session.close()
}

///|
async test "live owned WS binary receipt and peer Close metadata" {
  guard @env.get_env_var("SHANHAI_WS_OWNED_BINARY_PORT") is Some(value) else {
    return
  }
  let port = @string.parse_int(value)
  guard port > 0 && port <= 65535 else { fail("invalid owned WS binary port") }
  let session = ClientSession::connect(
    "127.0.0.1",
    port=port.to_uint16(),
    timeout_ms=2000,
  )
  defer session.abort()
  guard session.recv() is Some(greeting) else {
    fail("expected first frame after 101")
  }
  assert_eq(greeting.text(), Some("ready"))
  session.send_binary(b"\x00\xffbooks")
  guard session.recv() is Some(message) else { fail("expected binary receipt") }
  assert_eq(message.opcode, Binary)
  assert_eq(message.payload, b"\x01\xffbooks")
  assert_true(session.recv() is None)
  guard session.peer_close() is Some(close) else { fail("expected peer Close") }
  assert_eq(close.code, Some(1000))
  assert_eq(close.reason, "書架")
}

///|
async test "live owned authenticated WSS selects the offered catalog protocol" {
  guard @env.get_env_var("SHANHAI_WS_OWNED_AUTH_TLS_PORT") is Some(value) else {
    return
  }
  guard @env.get_env_var("SHANHAI_WS_OWNED_AUTH_TLS_CA") is Some(ca_file) else {
    fail("missing owned WSS CA")
  }
  let port = @string.parse_int(value)
  guard port > 0 && port <= 65535 else { fail("invalid owned WSS port") }
  let (session, selected) = ClientSession::connect_tls_protocols(
    "localhost",
    protocols=["catalog.v1", "catalog.v2"],
    port=port.to_uint16(),
    timeout_ms=3000,
    ca_file~,
    bearer_token="fixture-catalog",
  )
  defer session.abort()
  assert_eq(selected, "catalog.v2")
  session.send_text("catalog")
  guard session.recv() is Some(receipt) else {
    fail("expected catalog receipt")
  }
  assert_eq(receipt.opcode, Text)
  assert_eq(receipt.payload, b"catalog ready")
  session.close_with(code=1000, reason="done")
  guard session.peer_close() is Some(close) else { fail("expected close echo") }
  assert_eq(close.code, Some(1000))
  assert_eq(close.reason, "done")
}

///|
async test "live owned WS local abort interrupts a pending receive as Disconnected" {
  guard @env.get_env_var("SHANHAI_WS_OWNED_ABORT_PORT") is Some(value) else {
    return
  }
  let port = @string.parse_int(value)
  guard port > 0 && port <= 65535 else { fail("invalid owned WS abort port") }
  let session = ClientSession::connect(
    "127.0.0.1",
    port=port.to_uint16(),
    timeout_ms=3000,
  )
  check_owned_local_abort(session, port.to_uint16())
}

///|
async test "live owned WS abort during application Close is not a peer acknowledgement" {
  guard @env.get_env_var("SHANHAI_WS_OWNED_ABORT_CLOSE_PORT") is Some(value) else {
    return
  }
  let port = @string.parse_int(value)
  guard port > 0 && port <= 65535 else { fail("invalid owned WS abort port") }
  let session = ClientSession::connect(
    "127.0.0.1",
    port=port.to_uint16(),
    timeout_ms=3000,
  )
  check_owned_local_abort(session, port.to_uint16(), closing=true)
}

///|
async test "live owned WSS local abort interrupts a pending receive as Disconnected" {
  guard @env.get_env_var("SHANHAI_WS_OWNED_ABORT_TLS_PORT") is Some(value) else {
    return
  }
  guard @env.get_env_var("SHANHAI_WS_OWNED_ABORT_TLS_CA") is Some(ca_file) else {
    fail("missing WSS local-abort CA")
  }
  let port = @string.parse_int(value)
  guard port > 0 && port <= 65535 else { fail("invalid WSS local-abort port") }
  let session = ClientSession::connect_tls(
    "localhost",
    port=port.to_uint16(),
    timeout_ms=3000,
    ca_file~,
  )
  check_owned_local_abort(session, port.to_uint16())
}

///|
async fn check_owned_local_abort(
  session : ClientSession,
  port : UInt16,
  closing~ : Bool = false,
) -> Unit {
  defer session.abort()
  let signal : &@server.Transport = @server.TcpTransport::connect_host_once(
    "127.0.0.1",
    port~,
    timeout_ms=2000,
  )
  defer signal.close()
  if !closing {
    session.send_text("subscribe")
    guard session.recv() is Some(ready) else { fail("expected readiness") }
    assert_eq(ready.text(), Some("subscribed"))
  }
  @async.with_timeout(2000, () => {
    @async.with_task_group(group => {
      let pending = group.spawn(() => {
        let disconnected = try {
          if closing {
            session.close_with(code=1000, reason="done")
          } else {
            session.recv() |> ignore
          }
          false
        } catch {
          ClientSessionError::Disconnected => true
          err => raise err
        }
        assert_true(disconnected)
      })
      // The peer signals only after seeing our Pong or our application Close.
      guard signal.read_some(max_len=1) is Some(b"+") else {
        fail("peer did not witness the pending operation")
      }
      session.abort()
      pending.wait()
    })
  })
  assert_true(session.peer_close() is None)
  session.close()
}
