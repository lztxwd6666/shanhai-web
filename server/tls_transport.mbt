///|
/// A TLS transport for the server's connection loop.
///
/// The TLS binding is pumped explicitly: on every read we feed ciphertext in,
/// step the state machine, and hand plaintext back. On every write we hand
/// plaintext to the record layer and flush the resulting ciphertext.
///
/// This is what lets HTTPS share the exact HTTP driver that plaintext uses.
pub struct TlsTransport {
  /// The underlying socket.
  socket : &Transport
  /// The TLS connection.
  tls : @tls.Conn
  /// Whether the handshake has completed.
  mut ready : Bool
}

///|
/// Errors that can stop a TLS connection.
#derive(Debug)
pub(all) suberror TlsTransportError {
  /// The handshake did not complete.
  HandshakeFailed(String)
  /// The handshake did not complete inside its deadline.
  HandshakeTimeout
  /// The record layer failed.
  Record(String)
  /// The peer closed cleanly.
  Closed
}

///|
/// Wrap a socket in TLS, performing the handshake.
///
/// `handshake_timeout_ms` bounds the whole handshake. Without it a peer that
/// opens the socket and never sends a ClientHello occupies the connection slot
/// forever — the TLS analogue of slowloris, and the reason the plaintext path
/// has a head deadline. The deadline is passed in rather than read from a
/// clock so it is testable; the server supplies `config.head_timeout_ms`.
pub async fn TlsTransport::new(
  socket : &Transport,
  ctx : @tls.Context,
  handshake_timeout_ms~ : Int32 = 10_000,
  require_client_cert~ : Bool = false,
) -> TlsTransport raise TlsTransportError {
  let tls = @tls.Conn::new(ctx) catch {
    @tls.TlsError::BadCredentials(m) => raise HandshakeFailed(m)
    _ => raise HandshakeFailed("cannot create TLS connection")
  }
  let transport = { socket, tls, ready: false, }
  // The deadline is the whole handshake, not one read: a peer can trickle one
  // byte per interval forever, and each individual read would succeed.
  @async.with_timeout(
    handshake_timeout_ms,
    async fn() { transport.handshake() },
    error=HandshakeTimeout,
  ) catch {
    HandshakeTimeout => {
      tls.close()
      raise HandshakeTimeout
    }
    HandshakeFailed(m) => {
      tls.close()
      raise HandshakeFailed(m)
    }
    Record(m) => {
      tls.close()
      raise Record(m)
    }
    Closed => {
      tls.close()
      raise Closed
    }
    _ => {
      tls.close()
      raise HandshakeFailed("handshake failed")
    }
  }
  // TLS 1.3 sends CertificateRequest but does not abort an anonymous client
  // reliably, so a context that requires mutual TLS is enforced here: a
  // handshake with no client certificate is dropped, not served.
  if require_client_cert && !tls.has_peer_cert() {
    tls.close()
    raise HandshakeFailed("client certificate required")
  }
  transport
}

///|
/// Pump the handshake until it completes or needs more peer bytes.
async fn TlsTransport::handshake(
  self : TlsTransport,
) -> Unit raise TlsTransportError {
  for ;; {
    let step = self.tls.handshake()
    // OpenSSL can report WANT_READ while it has already queued output in the
    // write BIO (TLS 1.3 in particular). Always drain after a step, or the
    // handshake deadlocks with both sides waiting.
    self.flush_out()
    match step {
      @tls.Step::Done => {
        self.ready = true
        return
      }
      @tls.Step::NeedWrite => continue
      @tls.Step::NeedMore => {
        let chunk = self.socket.read_some(max_len=16384) catch {
          _ => raise HandshakeFailed("socket read failed")
        }
        match chunk {
          None => raise HandshakeFailed("peer closed during handshake")
          Some(data) => {
            if data.length() > 0 {
              self.tls.feed(data) catch {
                _ => raise HandshakeFailed("bad handshake record")
              }
            }
            self.flush_out()
          }
        }
      }
      @tls.Step::Failed => raise HandshakeFailed("handshake rejected")
    }
  }
}

///|
/// Write any pending ciphertext to the socket.
async fn TlsTransport::flush_out(
  self : TlsTransport,
) -> Unit raise TlsTransportError {
  let pending = self.tls.drain()
  if pending.length() > 0 {
    if !self.ready {

    }
    self.socket.write_all(pending) catch {
      _ => raise HandshakeFailed("socket write failed")
    }
  }
}

///|
/// Read plaintext, feeding and draining as needed.
pub async fn TlsTransport::read_plain(
  self : TlsTransport,
  max_len~ : Int32,
) -> Bytes? raise TlsTransportError {
  for ;; {
    let data = self.tls.read_some(max_len) catch {
      _ => raise Record("record layer failed")
    }
    match data {
      None => return None
      Some(chunk) =>
        if chunk.length() > 0 {
          return Some(chunk)
        } else {
          // Need more ciphertext from the peer.
          let raw = self.socket.read_some(max_len~) catch {
            _ => raise Record("socket read failed")
          }
          match raw {
            None => return None
            Some(ciphertext) =>
              if ciphertext.length() > 0 {
                self.tls.feed(ciphertext) catch {
                  _ => raise Record("bad record")
                }
                // TLS 1.3 can emit records (tickets, key updates) in response
                // to plaintext input; flush them before blocking again.
                self.flush_out()
              }
          }
        }
    }
  }
}

///|
/// Write plaintext, then flush ciphertext.
pub async fn TlsTransport::write_plain(
  self : TlsTransport,
  data : BytesView,
) -> Unit raise TlsTransportError {
  let mut offset = 0
  while offset < data.length() {
    let n = self.tls.write_some(data[offset:]) catch {
      _ => raise Record("record layer failed")
    }
    if n == 0 {
      // Record layer is backed up: flush and retry.
      self.flush_out()
    } else {
      offset = offset + n
      self.flush_out()
    }
  }
}

///|
/// Close the TLS connection cleanly, then the socket.
///
/// RFC 8446 §6.1: `close_notify` is the difference between an orderly close and
/// a truncation, so it must actually reach the peer. `SSL_shutdown` only queues
/// the alert in the memory BIO, so the sequence is: shutdown, drain, write the
/// ciphertext, and (when the peer has not already sent its own close_notify)
/// shutdown again — OpenSSL sends the alert on the first call and reports the
/// handshake complete on the second.
///
/// This is the close the server should call. `Transport::close` cannot be async
/// (the trait requires a synchronous close), so `close_inner` below only frees
/// the handle; a caller that has an async context uses this instead.
pub async fn TlsTransport::close_gracefully(self : TlsTransport) -> Unit {
  // A task group rather than a bare async fn: `add_defer` runs even if the
  // body is cancelled, and the group waits for it, so the alert is written and
  // the socket is closed on every path.
  @async.with_task_group(group => {
    group.add_defer(() => self.finish_close())
    if self.tls.shutdown() {
      let pending = self.tls.drain()
      if pending.length() > 0 {
        self.socket.write_all(pending) catch {
          _ => ()
        }
      }
      // A second shutdown moves a two-way close forward when the peer has not
      // answered; a failure here only means the alert could not be queued.
      ignore(self.tls.shutdown())
      let rest = self.tls.drain()
      if rest.length() > 0 {
        self.socket.write_all(rest) catch {
          _ => ()
        }
      }
    }
  })
}

///|
/// Free the TLS handle and close the socket. Idempotent.
fn TlsTransport::finish_close(self : TlsTransport) -> Unit {
  self.tls.close()
  self.socket.close()
}

///|
/// Close the TLS connection without an async context.
///
/// The `Transport` trait's `close` is synchronous, so the `close_notify` queued
/// by `SSL_shutdown` cannot be flushed here. Callers in an async context should
/// use `close_gracefully` instead; this path frees the handle and closes the
/// socket, which is what a cancelled or failed connection needs.
pub fn TlsTransport::close_conn(self : TlsTransport) -> Unit {
  self.close_inner()
}

///|
/// The negotiated TLS protocol version (`"TLSv1.3"`, `"TLSv1.2"`), for logs and
/// for a test that must prove which version a policy actually allowed.
pub fn TlsTransport::version(self : TlsTransport) -> String {
  self.tls.version()
}

///|
/// The protocol ALPN agreed with the peer (`"h2"`, `"http/1.1"`), or `None`
/// when the client offered no ALPN. Only meaningful after the handshake.
pub fn TlsTransport::alpn_selected(self : TlsTransport) -> String? {
  self.tls.alpn_selected()
}

///|
pub impl Transport for TlsTransport with fn peer_addr(self) {
  // TLS sits on top of the socket: the client address is the socket's.
  self.socket.peer_addr()
}

///|
pub impl Transport for TlsTransport with fn read_some(self, max_len~) {
  self.read_plain(max_len~)
}

///|
pub impl Transport for TlsTransport with fn write_all(self, data) {
  self.write_plain(data)
}

///|
pub impl Transport for TlsTransport with fn close(self) {
  self.close_inner()
}

///|
fn TlsTransport::close_inner(self : TlsTransport) -> Unit {
  self.close_conn()
}
