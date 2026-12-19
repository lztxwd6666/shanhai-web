///|
/// TLS server policy, handshake deadline, and orderly close (RFC 8446).
///
/// T1: a peer that opens the socket and never sends a ClientHello must not hold
/// the connection slot; the handshake is bounded by a deadline.
///
/// T2: every server context carries a minimum protocol version (TLS 1.2) and a
/// forward-secret AEAD cipher list, so a connection cannot negotiate obsolete
/// protocol versions or weak suites.
///
/// T3: a clean close sends `close_notify` and actually flushes the ciphertext to
/// the peer — an alert left in an in-memory BIO is the same as no alert at all.
///
/// The deadline test uses a transport that never delivers a byte. The
/// close_notify test asserts at the binding level that `SSL_shutdown`'s alert
/// is drainable, which is the exact defect: the old code freed the handle
/// before the alert was read out of the memory BIO.

///|
/// A transport that never produces a byte: the peer opened the socket and went
/// silent, the exact slowloris shape the handshake deadline exists for.
struct SilentTransport {
  written : @buffer.Buffer
  mut prefix : Bytes?
}

///|
fn SilentTransport::new() -> SilentTransport {
  { written: @buffer.Buffer(), prefix: None, }
}

///|
fn SilentTransport::new_with(prefix : Bytes) -> SilentTransport {
  { written: @buffer.Buffer(), prefix: Some(prefix), }
}

///|
pub impl Transport for SilentTransport with fn peer_addr(_self) {
  None
}

///|
pub impl Transport for SilentTransport with fn read_some(self, max_len~) {
  ignore(max_len)
  if self.prefix is Some(bytes) {
    self.prefix = None
    return Some(bytes)
  }
  // No data, no EOF: the deadline must fire.
  @async.sleep(10_000)
  None
}

///|
pub impl Transport for SilentTransport with fn write_all(self, data) {
  self.written.write_bytesview(data)
}

///|
pub impl Transport for SilentTransport with fn close(_self) {
  ()
}

///|
fn tls_test_ctx() -> @tls.Context raise {
  @tls.Context::new(
    "server/tls/test_fixtures/cert.pem", "server/tls/test_fixtures/key.pem",
  )
}

///|
async test "the handshake deadline stops a silent peer" {
  let t = SilentTransport::new()
  let transport : &Transport = t
  let start = @util.now_millis()
  let outcome = try {
    ignore(
      TlsTransport::new(transport, tls_test_ctx(), handshake_timeout_ms=100),
    )
    "completed"
  } catch {
    TlsTransportError::HandshakeTimeout => "timeout"
    _ => "other"
  }
  let elapsed = @util.now_millis() - start
  assert_eq(outcome, "timeout", msg=outcome)
  // The deadline is 100 ms; the point is that it fires promptly, not after the
  // 10 s the silent read would otherwise take.
  assert_true(elapsed < 5_000L, msg="elapsed=\{elapsed.to_string()}ms")
}

///|
async test "a malformed first record fails before the handshake deadline" {
  // Bytes that are not a TLS record fail the handshake immediately; the
  // generous 5 s deadline must not be what ends the attempt (and the test
  // does not spend 5 s waiting for it).
  let t = SilentTransport::new_with(b"not a tls record\r\n")
  let transport : &Transport = t
  let outcome = try {
    ignore(
      TlsTransport::new(transport, tls_test_ctx(), handshake_timeout_ms=5_000),
    )
    "completed"
  } catch {
    TlsTransportError::HandshakeTimeout => "timeout"
    TlsTransportError::HandshakeFailed(_) => "failed"
    _ => "other"
  }
  assert_eq(outcome, "failed", msg=outcome)
}

///|
async test "a server context enforces TLS 1.2 as the minimum version" {
  let ctx = tls_test_ctx()
  defer ctx.close()
  // 0x0303 is TLS 1.2 (RFC 8446 §4.1.2).
  assert_eq(ctx.min_version(), 0x0303)
}

///|
