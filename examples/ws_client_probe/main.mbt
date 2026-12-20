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
async fn main {
  let args = @env.args()
  let peer_closes = args.length() == 3 && args[2] == "peer-close"
  guard (args.length() == 2 || peer_closes) &&
    @string.parse_int(args[1]) is port &&
    port > 0 &&
    port <= 65535 else {
    fail("expected a loopback port and optional peer-close mode")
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
