///|
/// UDP bindings belong to a single QUIC event loop. Two concurrent listeners
/// on one endpoint would split connection state across unrelated processes.
test "a QUIC listener owns its port until close" {
  if !available() {
    return
  }
  let host = "127.0.0.1"
  let owner = UdpServer::bind(host~, port=0)
  defer owner.close()
  let port = owner.port()
  let exclusive = try {
    let other = UdpServer::bind(host~, port~)
    other.close()
    false
  } catch {
    QuicError::Connect(_) => true
    _ => fail("unexpected bind error")
  }
  assert_true(exclusive)
  owner.close()
  let next = UdpServer::bind(host~, port~)
  next.close()
}

///|
test "loopback UDP can reply using the source address returned by recv_raw" {
  if !available() {
    return
  }
  let host = "127.0.0.1"
  let listener = UdpServer::bind(host~, port=0)
  defer listener.close()
  let client = UdpServer::bind(host~, port=0)
  defer client.close()
  client.send(b"hello", host~, port=listener.port())
  let (packet, peer) = listener.recv_raw()
  assert_eq(packet, b"hello")
  listener.send_raw(b"welcome", peer)
  let (reply, source, port) = client.recv()
  assert_eq(reply, b"welcome")
  assert_eq(source, host)
  assert_eq(port, listener.port())
}

///|
test "connection close releases its timer and is idempotent" {
  if !available() {
    return
  }
  let config = Config::new(
    cert_path="server/tls/test_fixtures/cert.pem",
    key_path="server/tls/test_fixtures/key.pem",
  )
  defer config.close()
  let conn = Conn::accept(
    config,
    scid=b"local-id",
    odcid=b"",
    local_host="127.0.0.1",
    local_port=4433,
    peer_host="127.0.0.1",
    peer_port=50000,
  )
  defer conn.close()
  assert_false(conn.is_closed())
  assert_false(conn.is_established())
  assert_false(conn.is_timed_out())
  conn.close()
  assert_true(conn.is_closed())
  assert_eq(conn.timeout_nanos(), None)
  conn.on_timeout()
}
