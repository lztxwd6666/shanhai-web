///|
async fn receive_control(
  conn : @socket.Tcp,
  initial : Bytes,
  opcode : @ws.Opcode,
  expected : Bytes,
) -> Bytes {
  let pending = @buffer.Buffer()
  pending.write_bytesview(initial[:])
  for ;; {
    let bytes = pending.to_bytes()
    match @ws.decode(bytes[:], is_client=false) {
      @ws.Decoded::Frame(frame, used) => {
        assert_true(frame.opcode == opcode)
        assert_eq(frame.payload, expected)
        return bytes[used:].to_owned()
      }
      @ws.Decoded::NeedMore => {
        assert_true(bytes.length() < 127)
        let piece = conn.read_exactly(1)
        pending.write_bytesview(piece[:])
      }
    }
  }
}

///|
async fn exchange_text(conn : @socket.Tcp, initial : Bytes) -> Bytes {
  guard @util.crypto_random(4) is Some(mask) else { fail("no mask entropy") }
  let frame = @ws.encode_client_text("書架 café", mask~)
  conn.write(frame[:])
  let pending = @buffer.Buffer()
  pending.write_bytesview(initial[:])
  for ;; {
    let bytes = pending.to_bytes()
    if @ws.decode_client_text(bytes[:]) is Some((text, used)) {
      assert_eq(text, "saved: 書架 café")
      return bytes[used:].to_owned()
    }
    // The fixture sends one short complete text frame before any controls.
    assert_true(bytes.length() < 127)
    let piece = conn.read_exactly(1)
    pending.write_bytesview(piece[:])
  }
}

///|
async fn send_control(
  conn : @socket.Tcp,
  opcode : @ws.Opcode,
  payload : Bytes,
) -> Unit {
  guard @util.crypto_random(4) is Some(mask) else { fail("no mask entropy") }
  let frame = @ws.encode(
    { fin: true, rsv1: false, rsv2: false, rsv3: false, opcode, payload, },
    mask~,
  )
  conn.write(frame[:])
}

///|
async fn owned_session(
  port : UInt16,
  peer_closes : Bool,
  ca_file~ : String?,
  compressed~ : Bool,
) -> Unit {
  let session = if compressed {
    @ws.ClientSession::connect_deflate(
      if ca_file is Some(_) {
        "localhost"
      } else {
        "127.0.0.1"
      },
      port~,
      secure=ca_file is Some(_),
      timeout_ms=2000,
      ca_file?,
    )
  } else {
    match ca_file {
      Some(path) =>
        @ws.ClientSession::connect_tls(
          "localhost",
          port~,
          ca_file=path,
          timeout_ms=2000,
        )
      None => @ws.ClientSession::connect("127.0.0.1", port~, timeout_ms=2000)
    }
  }
  defer session.abort()
  assert_true(session.peer_close() is None)
  guard session.recv() is Some(greeting) else { fail("missing greeting") }
  assert_true(greeting.opcode is @ws.Text)
  assert_eq(greeting.text(), Some("welcome"))
  session.send_text("書架 café")
  guard session.recv() is Some(first) else { fail("missing first response") }
  assert_true(first.opcode is @ws.Text)
  assert_eq(first.text(), Some("saved: 書架 café"))
  session.send_text("second entry")
  guard session.recv() is Some(second) else { fail("missing second response") }
  assert_true(second.opcode is @ws.Text)
  assert_eq(second.text(), Some("saved: 書架"))
  assert_eq(second.compressed, compressed)
  session.send_binary(b"\x00\xffbooks")
  guard session.recv() is Some(binary) else { fail("missing binary response") }
  assert_true(binary.opcode is @ws.Binary)
  assert_eq(binary.bytes(), b"\x00\xffbooks")
  // A normal document crosses the default per-frame boundary, including a
  // split UTF-8 scalar. The peer acknowledges the complete message.
  let document = "a".repeat(65535) + "書" + "b".repeat(5000)
  session.send_text(document)
  guard session.recv() is Some(document_receipt) else {
    fail("missing document receipt")
  }
  assert_eq(document_receipt.text(), Some("document received"))
  let attachment = b"\x00" + Bytes::make(131070, b'Z') + b"\xff"
  session.send_binary(attachment)
  guard session.recv() is Some(attachment_receipt) else {
    fail("missing attachment receipt")
  }
  assert_eq(attachment_receipt.text(), Some("attachment received"))
  if peer_closes {
    assert_true(session.recv() is None)
  }
  session.close()
  guard session.peer_close() is Some(close) else {
    fail("missing observed normal close")
  }
  assert_eq(close.code, Some(1000))
  assert_eq(
    close.reason,
    if peer_closes {
      "catalog complete: 書架"
    } else {
      ""
    },
  )
}

///|
async fn owned_authenticated(
  port : UInt16,
  ca_file : String,
  application_close~ : Bool = false,
) -> Unit {
  guard @env.get_env_var("SHANHAI_WS_BEARER") is Some(token) else {
    fail("expected a configured fixture bearer token")
  }
  let session = @ws.ClientSession::connect_tls(
    "localhost",
    port~,
    target="/catalog",
    timeout_ms=2000,
    ca_file~,
    bearer_token=token,
  )
  defer session.abort()
  session.send_text("list books")
  guard session.recv() is Some(receipt) else { fail("missing catalog receipt") }
  assert_eq(receipt.text(), Some("catalog: 2 books"))
  if application_close {
    session.close_with(code=4001, reason="catalog complete: 書架")
  } else {
    session.close()
  }
  guard session.peer_close() is Some(close) else {
    fail("missing normal peer close")
  }
  if application_close {
    assert_eq(close.code, Some(4001))
    assert_eq(close.reason, "catalog complete: 書架")
  } else {
    assert_eq(close.code, Some(1000))
    assert_eq(close.reason, "")
  }
}

///|
async fn owned_ping(port : UInt16) -> Unit {
  let session = @ws.ClientSession::connect("127.0.0.1", port~, timeout_ms=2000)
  defer session.abort()
  session.send_text("start")
  guard session.recv() is Some(ready) else { fail("expected readiness") }
  assert_eq(ready.payload, b"armed")
  assert_true(session.ping())
  session.send_text("finish")
  for payload in [b"queued first", b"queued second", b"green tea"] {
    guard session.recv() is Some(message) else { fail("expected message") }
    assert_eq(message.opcode, @ws.Text)
    assert_eq(message.payload, payload)
  }
  session.close()
}

///|
async fn owned_protocol(
  port : UInt16,
  ca_file : String?,
  compressed : Bool,
  bearer_token? : String,
) -> Unit {
  let session = @ws.ClientSession::connect_protocol(
    if ca_file is Some(_) {
      "localhost"
    } else {
      "127.0.0.1"
    },
    protocol="catalog.v2",
    bearer_token?,
    port~,
    secure=ca_file is Some(_),
    timeout_ms=2000,
    ca_file?,
    compressed~,
  )
  defer session.abort()
  let count = if compressed { 32 } else { 1 }
  session.send_text("list books".repeat(count))
  guard session.recv() is Some(reply) else { fail("expected catalog reply") }
  assert_eq(reply.opcode, @ws.Text)
  assert_eq(reply.text(), Some("catalog.v2: 2 books".repeat(count)))
  assert_eq(reply.is_compressed(), compressed)
  session.close()
}

///|
async fn owned_multi(port : UInt16, ca_file : String) -> Unit {
  let (session, selected) = @ws.ClientSession::connect_tls_protocols(
    "localhost",
    port~,
    ca_file~,
    protocols=["catalog.v2", "catalog.v1"],
    bearer_token?=@env.get_env_var("SHANHAI_WS_BEARER"),
  )
  defer session.abort()
  assert_eq(selected, "catalog.v1")
  session.send_text("list books")
  guard session.recv() is Some(reply) else { fail("expected catalog reply") }
  assert_eq(reply.text(), Some("catalog.v1: 2 books"))
  session.close()
}

///|
async fn main {
  let args = @env.args()
  let mode = if args.length() >= 3 { args[2] } else { "" }
  let peer_closes = mode == "peer-close"
  let compressed = mode == "owned-deflate-client-close" ||
    mode == "owned-deflate-tls-peer-close"
  let owned = mode == "owned-peer-close" ||
    mode == "owned-client-close" ||
    mode == "owned-deflate-client-close"
  let tls_owned = mode == "owned-tls-peer-close" ||
    mode == "owned-tls-client-close" ||
    mode == "owned-deflate-tls-peer-close"
  guard (
      args.length() == 2 ||
      (
        args.length() == 3 &&
        (
          peer_closes ||
          owned ||
          mode == "owned-ping" ||
          mode == "owned-localhost" ||
          mode == "owned-ipv6" ||
          mode == "owned-ipv6-protocol" ||
          mode == "owned-ipv6-deflate" ||
          mode == "owned-text-feed" ||
          mode == "owned-protocol" ||
          mode == "owned-protocol-deflate"
        )
      ) ||
      (
        args.length() == 4 &&
        (
          tls_owned ||
          mode == "owned-protocol-tls" ||
          mode == "owned-protocol-deflate-tls" ||
          mode == "owned-multi-tls" ||
          mode == "owned-auth-tls" ||
          mode == "owned-app-close-tls" ||
          mode == "owned-auth-protocol-tls"
        )
      )
    ) &&
    @string.parse_int(args[1]) is port &&
    port > 0 &&
    port <= 65535 else {
    fail("expected a loopback port and optional peer-close mode")
  }
  if mode == "owned-auth-protocol-tls" {
    guard @env.get_env_var("SHANHAI_WS_BEARER") is Some(token) else {
      fail("expected a configured fixture bearer token")
    }
    owned_protocol(port.to_uint16(), Some(args[3]), true, bearer_token=token)
    return
  }
  if mode == "owned-auth-tls" || mode == "owned-app-close-tls" {
    owned_authenticated(
      port.to_uint16(),
      args[3],
      application_close=mode == "owned-app-close-tls",
    )
    return
  }
  if mode == "owned-multi-tls" {
    owned_multi(port.to_uint16(), args[3])
    return
  }
  if mode == "owned-protocol" || mode == "owned-protocol-deflate" {
    owned_protocol(port.to_uint16(), None, mode == "owned-protocol-deflate")
    return
  }
  if mode == "owned-protocol-tls" || mode == "owned-protocol-deflate-tls" {
    owned_protocol(
      port.to_uint16(),
      Some(args[3]),
      mode == "owned-protocol-deflate-tls",
    )
    return
  }
  if mode == "owned-text-feed" {
    read_text_feed(port.to_uint16())
    return
  }
  if mode == "owned-localhost" ||
    mode == "owned-ipv6" ||
    mode == "owned-ipv6-protocol" ||
    mode == "owned-ipv6-deflate" {
    owned_plain_endpoint(port.to_uint16(), mode)
    return
  }
  if mode == "owned-ping" {
    owned_ping(port.to_uint16())
    return
  }
  if owned || tls_owned {
    owned_session(
      port.to_uint16(),
      mode == "owned-peer-close" ||
      mode == "owned-tls-peer-close" ||
      mode == "owned-deflate-tls-peer-close",
      ca_file=if tls_owned { Some(args[3]) } else { None },
      compressed~,
    )
    return
  }
  let authority = "127.0.0.1:\{port}"
  @async.with_timeout(4000, async fn() {
    let conn = @socket.Tcp::connect(@socket.Addr::parse(authority))
    defer conn.close()
    let opening = @ws.exchange_client_opening(
      authority~,
      target="/",
      write=async fn(bytes) { conn.write(bytes[:]) },
      read=async fn(limit) {
        assert_true(limit > 0)
        let bytes = conn.read_exactly(1)
        Some(bytes)
      },
      timeout_ms=2000,
    )
    let unread = exchange_text(conn, opening.unread)
    if peer_closes {
      let close = b"\x03\xe8catalog complete"
      let rest = receive_control(conn, unread, @ws.Close, close)
      assert_true(rest.is_empty())
      send_control(conn, @ws.Close, close)
      return
    }
    send_control(conn, @ws.Ping, b"catalog")
    let unread = receive_control(conn, unread, @ws.Pong, b"catalog")
    send_control(conn, @ws.Close, b"\x03\xe8")
    let rest = receive_control(conn, unread, @ws.Close, b"\x03\xe8")
    assert_true(rest.is_empty())
  })
}
