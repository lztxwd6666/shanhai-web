///|
/// A byte-stream connection the HTTP driver can read from and write to.
///
/// Both plaintext TCP and TLS implement this, which is what lets the same
/// driver serve both without a generic parameter leaking into the App API.
pub(open) trait Transport {
  async fn read_some(self : Self, max_len~ : Int32) -> Bytes?
  async fn write_all(self : Self, data : BytesView) -> Unit
  fn close(self : Self) -> Unit
  /// The peer's address as `ip:port`, or `None` when the transport cannot say
  /// (a test pipe, a mesh link). A middleware that rate-limits, logs, or audits
  /// by client needs this; it did not exist, so those were impossible.
  fn peer_addr(self : Self) -> String?
}

///|
pub impl Transport for @socket.Tcp with fn read_some(self, max_len~) {
  // Peek the existing socket reader's buffer and consume only the requested
  // prefix. Reading an entire chunk and truncating the returned Bytes drops
  // the suffix, including coalesced HTTP/2 headers after the sniffed preface.
  guard max_len > 0 else { return Some(b"") }
  match self.peek() {
    None => None
    Some(data) => {
      let take = data.length().min(max_len)
      let out = data[:take].to_owned()
      self.drop_exactly(take)
      Some(out)
    }
  }
}

///|
pub impl Transport for @socket.Tcp with fn write_all(self, data) {
  @socket.Tcp::write(self, data)
}

///|
pub impl Transport for @socket.Tcp with fn close(self) {
  @socket.Tcp::close(self)
}

///|
pub impl Transport for @socket.Tcp with fn peer_addr(self) {
  Some(@socket.Tcp::remote_addr(self).to_string())
}

///|
/// A buffered reader over a transport: fills a growable buffer and hands out
/// the bytes the HTTP parser needs.
pub struct Conn {
  transport : &Transport
}

///|
pub fn Conn::new(transport : &Transport) -> Conn {
  { transport, }
}

///|
/// Read `n` bytes exactly, or `None` on clean EOF before any byte.
pub async fn Conn::read_exactly(self : Conn, n : Int32) -> Bytes? {
  if n == 0 {
    return Some(b"")
  }
  let out = @buffer.Buffer(capacity=n)
  let mut remaining = n
  while remaining > 0 {
    let chunk = self.transport.read_some(max_len=remaining) catch {
      _ => return None
    }
    match chunk {
      None => if out.length() == 0 { return None } else { return None }
      Some(data) => {
        out.write_bytesview(data)
        remaining = remaining - data.length()
        if remaining < 0 {
          // Transport returned more than asked; impossible for a well-behaved
          // implementation, but clamping keeps the buffer consistent.
          remaining = 0
        }
      }
    }
  }
  Some(out.to_bytes())
}

///|
/// Write a complete byte run.
pub async fn Conn::write(self : Conn, data : BytesView) -> Unit {
  self.transport.write_all(data)
}

///|
pub fn Conn::close(self : Conn) -> Unit {
  self.transport.close()
}
