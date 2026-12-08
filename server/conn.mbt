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
/// Build a connection whose buffer already contains bytes read from the socket.
///
/// Protocol detection has to look at the first bytes before choosing a driver;
/// for the HTTP/1.x driver those bytes are then handed back through here so the
/// parser sees the stream from byte zero.
pub fn Connection::with_prefix(
  transport : &Transport,
  prefix : Bytes,
) -> Connection {
  let buffer = @buffer.Buffer(capacity=READ_CHUNK)
  buffer.write_bytesview(prefix)
  { transport, buffer, pos: 0, }
}

///|
/// The bytes read during sniffing, as a copy.
///
/// Used by the h2c detector to decide the protocol without consuming the stream.
pub fn Connection::peek(self : Connection) -> Bytes {
  self.available().to_owned()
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
/// How many unconsumed bytes the connection holds.
///
/// Used to tell "idle between requests" (zero buffered, close quietly) from
/// "a request started and stalled" (bytes buffered, answer 408).
pub fn Connection::buffered(self : Connection) -> Int32 {
  self.buffer.length() - self.pos
}

///|
/// The unconsumed bytes, as an owned copy.
///
/// A `BytesView` into `buffer` cannot be handed across an `.await`: `fill`
/// mutates the buffer, and MoonBit's borrow checker does not allow a view to
/// outlive a mutation of its owner. Copying is the simple correct answer.
///
/// The cost is bounded by `compact`: consumed bytes are dropped once they
/// exceed half the buffer, so the copy is at most the size of an in-flight
/// request plus one read chunk (8 KiB), not the whole connection lifetime.
fn Connection::available(self : Connection) -> BytesView {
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
    // Propagate the parser's error: swallowing it here would turn a malformed
    // request into a silent close instead of a 400.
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

///|
/// Read a fixed-length body of `n` bytes.
///
/// `limit` defaults to `default_body_limit`; a route that declares its own cap
/// passes it so the check lives here, next to the read it guards, and applies
/// the same in both framings.
pub async fn Connection::read_body(
  self : Connection,
  n : Int64,
  limit~ : Int64 = default_body_limit,
) -> Bytes {
  if n > limit {
    raise @http.BodyError::TooLarge(limit~, got=n)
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
/// The body as an incremental reader over the connection.
///
/// Unlike `read_body`, this does not buffer: each call returns the next slice
/// the transport already holds. The handler caps the total with
/// `Payload::read_all(limit=...)`; a handler that streams to a file or another
/// socket applies its own backpressure.
pub fn Connection::stream_body(
  self : Connection,
  framing : @http.Framing,
  limit~ : Int64 = default_body_limit,
) -> @web.Payload {
  let read = async fn(max_len : Int32) {
    if self.available().length() == 0 {
      if !self.fill() {
        return None
      }
    }
    let data = self.available()
    let take = min_i32(data.length(), max_len)
    let out = data[:take].to_owned()
    self.consume(take)
    Some(out)
  }
  let remaining = match framing {
    @http.Framing::Length(n) => Some(n)
    // A request with no body is already exhausted; reporting that up front lets
    // a handler skip the read without touching the transport.
    @http.Framing::None => Some(0L)
    _ => None
  }
  @web.Payload::new(read~, remaining~, limit=Some(limit))
}

///|

///|
/// Read a chunked body, decoding as data arrives.
///
/// `limit` caps the decoded size; the default is the server's buffered cap.
pub async fn Connection::read_chunked(
  self : Connection,
  limit~ : Int64 = default_body_limit,
) -> Bytes {
  let out = @buffer.Buffer()
  for ;; {
    match @http.decode_chunked(self.available(), max_body=limit) {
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
/// Write raw bytes to the peer, outside the response framing.
///
/// Used for an interim `100 Continue`, which is not a response with a body and
/// therefore does not go through `write_response`.
pub async fn Connection::write_raw(self : Connection, data : Bytes) -> Unit {
  self.transport.write_all(data)
}

///|
/// Write a response head and body.
///
/// A streaming response carries its producer on the `web.Response`, so the
/// driver reads it directly — there is nothing to look up and no token.
pub async fn Connection::write_response(
  self : Connection,
  response : @web.Response,
  version : @http.Version,
  verb : @http.Method,
) -> Unit {
  let buf = @buffer.Buffer()
  let streamed = response.is_streaming()
  // RFC 9112 §6.1: a chunked coding must not be sent to an HTTP/1.0 peer. For
  // 1.0 the only legal framing for an unknown length is close-delimited, so the
  // producer's bytes are written raw and the close ends the body.
  let stream_ok = match version {
    @http.Http10 => false
    _ => true
  }
  let inner = response.inner()
  // `wire_body` applies the HEAD rule and the bodyless-status rule together, so
  // a 204/304 with an attached body does not put bytes on the wire.
  let body = inner.wire_body(verb)
  // A HEAD response and a bodyless status must not run a stream producer
  // either; that is the same rule that empties the fixed body.
  let write_body = match verb {
    @http.Method::Head => false
    _ => inner.status().allows_body()
  }
  // Headers the driver adds at send time must go before the terminating blank
  // line; they are computed here and passed to the serializer.
  let extra : Array[(String, String)] = []
  for cookie in response.cookies() {
    extra.push(("Set-Cookie", cookie))
  }
  if streamed &&
    write_body &&
    stream_ok &&
    !inner.headers().contains("Transfer-Encoding") {
    extra.push(("Transfer-Encoding", "chunked"))
  }
  // HTTP/1.0 has no persistent connections, and this driver closes a 1.0
  // connection after every response (`Request::wants_close` is true by
  // default). Advertising `Connection: keep-alive` here would promise
  // something the loop does not do, so the header is not added.
  inner.write_head_with(buf, version, verb, extra~)
  // `write_head` already wrote the blank line that ends the head; writing
  // another would prepend a CRLF to every body and make Content-Length wrong.
  buf.write_bytesview(body)
  self.transport.write_all(buf.to_bytes())
  // A connection takeover (WebSocket, CONNECT) owns the socket from here: the
  // handler reads and writes raw bytes and the HTTP loop does not touch the
  // connection again.
  match response.take_upgrade() {
    Some(handler) => {
      let sink = RawSink::new(self.transport)
      let read = async fn() { self.read_raw_chunk() }
      handler(sink, read)
      return
    }
    None => ()
  }
  if !write_body {
    return
  }
  match response.take_stream() {
    None => ()
    Some(produce) =>
      if stream_ok {
        let sink = ChunkedSink::new(self.transport)
        produce(sink) catch {
          _ => ()
        }
        sink.finish() catch {
          _ => ()
        }
      } else {
        let sink = RawSink::new(self.transport)
        produce(sink) catch {
          _ => ()
        }
      }
  }
}

///|
/// Read the next raw bytes from the connection for a takeover handler.
///
/// Bytes already buffered (a WebSocket client may send a frame in the same
/// segment as the handshake) are returned first, so nothing is lost at the
/// boundary between HTTP and the upgraded protocol.
async fn Connection::read_raw_chunk(self : Connection) -> Bytes? {
  let buffered = self.available().to_owned()
  if buffered.length() > 0 {
    self.consume(buffered.length())
    return Some(buffered)
  }
  self.transport.read_some(max_len=16384) catch {
    _ => None
  }
}

///|
pub fn Connection::close(self : Connection) -> Unit {
  self.transport.close()
}

///|
/// A `BodySink` that writes each chunk to the connection as a chunked
/// transfer-coding frame.
///
/// This is the implementation the server supplies to `web.Response::stream`
/// producers: SSE events, chunked downloads, and anything else that produces
/// data after the head is on the wire.
pub struct ChunkedSink {
  transport : &Transport
  mut finished : Bool
}

///|
pub fn ChunkedSink::new(transport : &Transport) -> ChunkedSink {
  { transport, finished: false, }
}

///|
/// Write the terminating zero chunk.
pub async fn ChunkedSink::finish(self : ChunkedSink) -> Unit {
  if !self.finished {
    self.finished = true
    self.transport.write_all(b"0\r\n\r\n")
  }
}

///|
pub impl @web.BodySink for ChunkedSink with fn write(self, data) {
  if self.finished || data.length() == 0 {
    return
  }
  let buf = @buffer.Buffer()
  @http.encode_chunk(buf, data)
  self.transport.write_all(buf.to_bytes())
}

///|
pub impl @web.BodySink for ChunkedSink with fn end(self) {
  self.finish()
}

///|
/// A sink that writes plaintext straight to the connection, for an HTTP/1.0
/// peer where chunked framing is not legal and the body is close-delimited.
pub struct RawSink {
  transport : &Transport
}

///|
pub fn RawSink::new(transport : &Transport) -> RawSink {
  { transport, }
}

///|
pub impl @web.BodySink for RawSink with fn write(self, data) {
  if data.length() > 0 {
    self.transport.write_all(data)
  }
}

///|
pub impl @web.BodySink for RawSink with fn end(_self) {

}
