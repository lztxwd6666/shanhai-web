///|
/// One HTTP/1.x connection: reads requests, hands them to a dispatcher, writes
/// responses, and decides whether to keep the connection open.
///
/// Unparsed bytes live in one growable buffer. The parser reports how many
/// bytes the head consumed, and any body bytes that arrived with the head are
/// already in the buffer.
pub struct Connection {
  transport : &Transport
  mut buffer : @buffer.Buffer
  /// Offset of the first unconsumed byte in `buffer`.
  mut pos : Int32
}

///|
/// How much to read from the socket at a time.
const READ_CHUNK : Int32 = 8192

///|
/// The maximum body size buffered by default (2 MiB, matching actix-web's
/// `PayloadConfig` default).
pub let default_body_limit : Int64 = 2L * 1024L * 1024L

///|
pub fn Connection::new(transport : &Transport) -> Connection {
  { transport, buffer: @buffer.Buffer(capacity=READ_CHUNK), pos: 0, }
}

///|
/// Append up to `READ_CHUNK` bytes to the buffer. Returns `false` at EOF.
pub async fn Connection::fill(self : Connection) -> Bool {
  match self.transport.read_some(max_len=READ_CHUNK) {
    None => false
    Some(data) => {
      self.buffer.write_bytesview(data)
      true
    }
  }
}

///|
fn min_i32(a : Int32, b : Int32) -> Int32 {
  if a < b {
    a
  } else {
    b
  }
}

///|
/// The unconsumed bytes.
fn Connection::available(self : Connection) -> BytesView {
  // `to_bytes` copies; the view is taken from the copy so the borrow does not
  // alias the mutable buffer across suspension points.
  self.buffer.to_bytes()[self.pos:]
}

///|
/// Mark `n` bytes consumed and compact when the prefix grows large.
fn Connection::consume(self : Connection, n : Int32) -> Unit {
  self.pos = self.pos + n
  if self.pos > 16384 && self.pos * 2 > self.buffer.length() {
    let snapshot = self.buffer.to_bytes()
    let rest = snapshot[self.pos:]
    let fresh = @buffer.Buffer(capacity=min_i32(rest.length(), 512))
    fresh.write_bytesview(rest)
    self.buffer = fresh
    self.pos = 0
  }
}

///|
/// The outcome of reading a head.
pub(all) enum HeadOutcome {
  /// A complete request head, with whatever body bytes already arrived still
  /// in the connection buffer.
  Ready(@http.Request)
  /// The peer closed the connection at a message boundary.
  Closed
}

///|
/// Read one request head, filling the buffer until the head is complete.
pub async fn Connection::read_head(
  self : Connection,
  limits~ : @http.Limits = @http.default_limits,
) -> HeadOutcome {
  for ;; {
    let parsed = @http.parse_head(self.available(), limits~)
    match parsed {
      @http.Parsed::Complete(req, consumed) => {
        self.consume(consumed)
        return HeadOutcome::Ready(req)
      }
      @http.Parsed::Incomplete => {
        if self.available().length() > limits.head {
          raise @http.ParseError::TooLarge("request head too large")
        }
        if !self.fill() {
          // EOF: a clean close between messages is fine; a partial head is not.
          if self.available().length() == 0 {
            return HeadOutcome::Closed
          } else {
            raise @http.ParseError::Malformed("unexpected EOF in request head")
          }
        }
      }
    }
  }
}

///|
/// Read a fixed-length body of `n` bytes.
pub async fn Connection::read_body(self : Connection, n : Int64) -> Bytes {
  if n > default_body_limit {
    raise @http.BodyError::TooLarge(limit=default_body_limit, got=n)
  }
  let total = n.to_int()
  let out = @buffer.Buffer(capacity=total)
  while out.length() < total {
    let available = self.available().length()
    if available == 0 {
      if !self.fill() {
        raise @http.BodyError::BadLength("unexpected EOF in body")
      }
      continue
    }
    let take = min_i32(available, total - out.length())
    out.write_bytesview(self.available()[:take])
    self.consume(take)
  }
  out.to_bytes()
}

///|
/// Read a chunked body, decoding as data arrives.
pub async fn Connection::read_chunked(self : Connection) -> Bytes {
  let out = @buffer.Buffer()
  for ;; {
    match @http.decode_chunked(self.available(), max_body=default_body_limit) {
      @http.Chunked::Done(body, consumed) => {
        out.write_bytesview(body)
        self.consume(consumed)
        return out.to_bytes()
      }
      @http.Chunked::Incomplete =>
        if !self.fill() {
          raise @http.BodyError::BadChunkSize("unexpected EOF in chunked body")
        }
    }
  }
}

///|
/// Write a response head and buffered body.
pub async fn Connection::write_response(
  self : Connection,
  response : @web.Response,
  version : @http.Version,
  verb : @http.Method,
) -> Unit {
  let buf = @buffer.Buffer()
  let inner = response.inner()
  inner.write_head(buf, version, verb)
  for cookie in response.cookies() {
    buf.write_string_utf8("Set-Cookie: ")
    buf.write_string_utf8(cookie)
    buf.write_string_utf8("\r\n")
  }
  match verb {
    Head => ()
    _ =>
      match inner.body() {
        @http.Body::Empty => ()
        @http.Body::Bytes(b) => buf.write_bytesview(b)
      }
  }
  self.transport.write_all(buf.to_bytes())
}

///|
pub fn Connection::close(self : Connection) -> Unit {
  self.transport.close()
}
