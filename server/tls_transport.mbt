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
  /// The record layer failed.
  Record(String)
  /// The peer closed cleanly.
  Closed
}

///|
/// Wrap a socket in TLS, performing the handshake.
pub async fn TlsTransport::new(
  socket : &Transport,
  ctx : @tls.Context,
) -> TlsTransport raise TlsTransportError {
  let tls = @tls.Conn::new(ctx) catch {
    @tls.TlsError::BadCredentials(m) => raise HandshakeFailed(m)
    _ => raise HandshakeFailed("cannot create TLS connection")
  }
  let transport = { socket, tls, ready: false, }
  transport.handshake() catch {
    _ => {
      tls.close()
      raise HandshakeFailed("handshake failed")
    }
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
pub fn TlsTransport::close_conn(self : TlsTransport) -> Unit {
  self.tls.close()
  self.socket.close()
}

///|
/// The protocol ALPN agreed with the peer (`"h2"`, `"http/1.1"`), or `None`
/// when the client offered no ALPN. Only meaningful after the handshake.
pub fn TlsTransport::alpn_selected(self : TlsTransport) -> String? {
  self.tls.alpn_selected()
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
  self.tls.close()
  self.socket.close()
}
