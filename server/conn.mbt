///|
/// One HTTP/1.x connection: reads requests, hands them to a dispatcher, writes
/// responses, and decides whether to keep the connection open.
///
/// Unparsed bytes live in one growable buffer. The parser reports how many
/// bytes the head consumed, and any body bytes that arrived with the head are
/// already in the buffer.
///
/// The buffer is a hand-rolled `Bytes` rather than `@buffer.Buffer`: the parser
/// needs a `BytesView` of the unconsumed region, and `Buffer` only exposes an
/// `ArrayView[Byte]`, so every parse attempt used to copy the whole buffer with
/// `to_bytes()`. Reading a request is `head + body` bytes; copying them again on
/// each refill was pure waste.
pub struct Connection {
  transport : &Transport
  /// Backing storage. Valid bytes are `[0, len)`, not the whole array.
  ///
  /// A `FixedArray[Byte]` is used rather than `Bytes` because the incoming
  /// socket chunk must be blitted in place; `Bytes` is immutable and its only
  /// write path is copying into a fresh allocation.
  mut data : FixedArray[Byte]
  mut len : Int32
  /// Offset of the first unconsumed byte in `data`.
  mut pos : Int32
  /// How far the head terminator search has already looked.
  ///
  /// A head arriving across several reads would otherwise rescan the whole
  /// buffer for CRLFCRLF on every refill. The bytes before this offset are
  /// known not to contain a terminator that ends past it, so the next scan can
  /// start at `pos + scanned - 3` (three bytes of overlap keep a split
  /// terminator visible) and still miss nothing.
  mut scanned : Int32
}

///|
/// How much to read from the socket at a time.
const READ_CHUNK : Int32 = 8192

///|
/// Initial capacity of a connection buffer.
const INITIAL_CAPACITY : Int32 = 16384

///|
/// The maximum body size buffered by default (2 MiB, matching actix-web's
/// `PayloadConfig` default).
pub let default_body_limit : Int64 = 2L * 1024L * 1024L

///|
/// The largest body that can be buffered in one allocation.
///
/// A buffered body becomes a `FixedArray[Byte]` sized by `Int32`, so a length
/// past `Int32::max` cannot be represented and `to_int()` would truncate it.
pub let max_buffered_body : Int64 = 2147483647L

///|
pub fn Connection::new(transport : &Transport) -> Connection {
  {
    transport,
    data: FixedArray::make(INITIAL_CAPACITY, b'\x00'),
    len: 0,
    pos: 0,
    scanned: 0,
  }
}

///|
/// The peer's address, when the transport can report it.
pub fn Connection::peer_addr(self : Connection) -> String? {
  self.transport.peer_addr()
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
  let data : FixedArray[Byte] = FixedArray::make(INITIAL_CAPACITY, b'\x00')
  data.blit_from_bytes(0, prefix, 0, prefix.length())
  { transport, data, len: prefix.length(), pos: 0, scanned: 0, }
}

///|
/// The bytes read during sniffing, as a copy.
///
/// Used by the h2c detector to decide the protocol without consuming the stream.
pub fn Connection::peek(self : Connection) -> Bytes {
  self.available().to_owned()
}

///|
/// Ensure `extra` more bytes fit, growing geometrically.
fn Connection::reserve(self : Connection, extra : Int32) -> Unit {
  let needed = self.len + extra
  if needed <= self.data.length() {
    return
  }
  let mut capacity = self.data.length()
  while capacity < needed {
    capacity = capacity * 2
  }
  let grown : FixedArray[Byte] = FixedArray::make(capacity, b'\x00')
  grown.blit_from_bytes(
    0,
    FixedArray::unsafe_reinterpret_as_bytes(self.data),
    0,
    self.len,
  )
  self.data = grown
}

///|
/// Append up to `READ_CHUNK` bytes to the buffer. Returns `false` at EOF.
pub async fn Connection::fill(self : Connection) -> Bool {
  match self.transport.read_some(max_len=READ_CHUNK) {
    None => false
    Some(chunk) => {
      self.append(chunk)
      true
    }
  }
}

///|
/// Append bytes to the end of the buffer.
fn Connection::append(self : Connection, chunk : Bytes) -> Unit {
  let n = chunk.length()
  self.reserve(n)
  self.data.blit_from_bytes(self.len, chunk, 0, n)
  self.len = self.len + n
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
  self.len - self.pos
}

///|
/// The unconsumed bytes, as a view over the connection buffer.
///
/// No copy: the view is valid until the next mutation (`fill` or `consume`).
/// Callers that need the bytes across an `.await` copy explicitly.
fn Connection::available(self : Connection) -> BytesView {
  FixedArray::unsafe_reinterpret_as_bytes(self.data).unsafe_view(
    start=self.pos,
    end=self.len,
  )
}

///|
/// Mark `n` bytes consumed and compact when the consumed prefix grows large.
///
/// `Bytes` is immutable, so compaction moves the unconsumed tail into a fresh
/// buffer sized to the next read chunk plus whatever is already buffered. This
/// runs once per ~16 KiB consumed, not per request, so the allocation is
/// negligible; the per-request path never copies.
fn Connection::consume(self : Connection, n : Int32) -> Unit {
  self.pos = self.pos + n
  if self.pos > 16384 && self.pos * 2 > self.len {
    let rest = self.len - self.pos
    let capacity = if rest + READ_CHUNK > INITIAL_CAPACITY {
      rest + READ_CHUNK
    } else {
      INITIAL_CAPACITY
    }
    let fresh : FixedArray[Byte] = FixedArray::make(capacity, b'\x00')
    if rest > 0 {
      FixedArray::unsafe_blit(fresh, 0, self.data, self.pos, rest)
    }
    self.data = fresh
    self.len = rest
    self.pos = 0
    self.scanned = 0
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
    // `scanned` is how much of the buffer the previous attempt proved free of a
    // head terminator. `parse_head_from` resumes there, so a head split across
    // many reads is scanned once instead of once per read.
    let view = self.available()
    // Propagate the parser's error: swallowing it here would turn a malformed
    // request into a silent close instead of a 400.
    let parsed = @http.parse_head_from(view, self.scanned, limits~)
    match parsed {
      @http.Parsed::Complete(req, consumed) => {
        self.consume(consumed)
        self.scanned = 0
        return HeadOutcome::Ready(req)
      }
      @http.Parsed::Incomplete => {
        if view.length() > limits.head {
          raise @http.ParseError::TooLarge("request head too large")
        }
        // Everything seen so far held no complete head, so the next attempt
        // starts from the end of this buffer.
        self.scanned = view.length()
        if !self.fill() {
          // EOF: a clean close between messages is fine; a partial head is not.
          if self.available().length() == 0 {
            return HeadOutcome::Closed
          } else {
            // EOF is an I/O condition, not a verdict on the bytes: the parser
            // variant lets the driver close quietly instead of writing a 400
            // into a socket the peer has already shut down.
            raise @http.ParseError::UnexpectedEof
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
  // `n.to_int()` truncates a 64-bit length to 32 bits, so a route that declared
  // a body_limit past Int32::max could ask for a 3 GiB body and get a short
  // read against a garbage-sized buffer. Refuse it as its own error rather
  // than silently reading the wrong number of bytes.
  if n > max_buffered_body {
    raise @http.BodyError::TooLarge(limit~, got=n)
  }
  let total = n.to_int()
  let out : FixedArray[Byte] = FixedArray::make(total, b'\x00')
  let mut written = 0
  while written < total {
    let available = self.buffered()
    if available == 0 {
      if !self.fill() {
        raise @http.BodyError::BadLength("unexpected EOF in body")
      }
      continue
    }
    let take = min_i32(available, total - written)
    FixedArray::unsafe_blit(out, written, self.data, self.pos, take)
    written = written + take
    self.consume(take)
  }
  out.unsafe_reinterpret_as_bytes()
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
    let take = min_i32(self.buffered(), max_len)
    // Copy straight out of the backing array into the exact-size result; the
    // old path made a `BytesView`, then copied that view with `to_owned`.
    let out = FixedArray::make(take, b'\x00')
    FixedArray::unsafe_blit(out, 0, self.data, self.pos, take)
    self.consume(take)
    Some(out.unsafe_reinterpret_as_bytes())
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
  // The decoded-size cap alone does not bound the raw buffer: a flood of tiny
  // chunks (or large chunk extensions) can make the framing bytes far exceed
  // the decoded bytes. Bound the raw bytes too, with generous headroom.
  let raw_cap = limit * 8L + 65536L
  for ;; {
    guard self.available().length().to_int64() <= raw_cap else {
      raise @http.BodyError::TooLarge(
        limit=raw_cap,
        got=self.available().length().to_int64(),
      )
    }
    // The remaining allowance shrinks as chunks are accepted, so the total
    // decoded size cannot exceed the caller's cap across independent chunks.
    let remaining = limit - out.length().to_int64()
    match @http.decode_chunked(self.available(), max_body=remaining) {
      @http.Chunked::Done(body, consumed) => {
        out.write_bytesview(body)
        self.consume(consumed)
        return out.to_bytes()
      }
      @http.Chunked::Incomplete(decoded, consumed) => {
        // Keep what the prefix already framed and drop it. Discarding progress
        // and refilling re-decoded the same prefix from offset 0 forever, so a
        // chunk bigger than one read never completed.
        out.write_bytesview(decoded)
        if consumed > 0 {
          self.consume(consumed)
        }
        if !self.fill() {
          raise @http.BodyError::BadChunkSize("unexpected EOF in chunked body")
        }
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
  // `write_head_with` owns the head rules (status line, Date, field validation,
  // framing). This driver only chooses the two facts it owns: whether the
  // transport may carry chunked framing, and which fields it computes at send
  // time. `body` is the same `wire_body` rule the head writer derives its
  // `Content-Length` from.
  let body = inner.wire_body(verb)
  // A HEAD response and a bodyless status must not run a stream producer
  // either; that is the same rule that empties the fixed body.
  let write_body = should_run_producer(verb, inner.status())
  // Headers the driver adds at send time must go before the terminating blank
  // line; they are computed here and passed to the serializer.
  let extra : Array[(String, String)] = []
  for cookie in response.cookies() {
    extra.push(("Set-Cookie", cookie))
  }
  // The serializer owns framing and drops a handler-supplied
  // Transfer-Encoding, so the driver is the only source of this field.
  let streaming_body = streamed && write_body
  // A sized stream knows how much it will write. The head then carries the
  // length and the body needs no chunked coding, which is also what lets a
  // HEAD report the size of the body a GET would return. A bodyless status
  // has no length to advertise (RFC 9110 §8.6).
  let declared = match response.stream_length() {
    Some(n) if inner.status().allows_body() => Some(n)
    _ => None
  }
  match declared {
    Some(n) => extra.push(("Content-Length", n.to_string()))
    None =>
      if streaming_body && stream_ok {
        extra.push(("Transfer-Encoding", "chunked"))
      }
  }
  // HTTP/1.0 has no persistent connections, and this driver closes a 1.0
  // connection after every response (`Request::wants_close` is true by
  // default). Advertising `Connection: keep-alive` here would promise
  // something the loop does not do, so the header is not added.
  inner.write_head_with(buf, version, verb, extra~)
  // `write_head` already wrote the blank line that ends the head; writing
  // another would prepend a CRLF to every body and make Content-Length wrong.
  buf.write_bytesview(body)
  // A head and a fixed-length body are already-produced output: once a request
  // has been accepted, a shutdown cancellation must not truncate them. The
  // write is the one protected region of a non-streaming response.
  @async.protect_from_cancel(async fn() {
    self.transport.write_all(buf.to_bytes())
  })
  // A connection takeover (WebSocket, CONNECT) owns the socket from here: the
  // handler reads and writes raw bytes and the HTTP loop does not touch the
  // connection again. It is deliberately outside the shield: a takeover that
  // cannot see a cancellation would ignore shutdown forever.
  match response.take_upgrade() {
    Some(handler) => {
      let sink = RawSink::new(self.transport)
      let read = async fn() { self.read_raw_chunk() }
      handler(sink, read)
      return
    }
    None => ()
  }
  if !write_body || !streaming_body {
    return
  }
  match response.take_stream() {
    None => ()
    Some(produce) =>
      match declared {
        Some(n) => {
          let sink = SizedSink::new(self.transport, n)
          // A producer that fails leaves the body short of the length the
          // head promised, so the connection cannot carry another message.
          let mut producer_failed = false
          // A streaming producer runs unshielded under `handle_cancellation`,
          // like the chunked path: `Some` means it finished on its own,
          // `None` means shutdown cut it mid-stream.
          match
            @async.handle_cancellation(async fn() {
              produce(sink) catch {
                _ => producer_failed = true
              }
            }) {
            // Cancelled: the shutdown truncated the stream. The peer sees a
            // body shorter than `Content-Length` and a closed connection,
            // which is how a truncated response is recognised.
            None => ()
            Some(_) =>
              if producer_failed || sink.written != n {
                // The framing is broken: the head promised `n` bytes and the
                // body is not `n` bytes. Closing the connection is the only
                // way to tell the peer the response is incomplete; keeping it
                // open would make the next response look like part of this
                // body.
                self.transport.close()
              }
          }
        }
        None =>
          if stream_ok {
            let sink = ChunkedSink::new(self.transport)
            // A streaming producer runs unshielded under `handle_cancellation`.
            // `Some` means it finished on its own, and only then is the terminating
            // zero chunk written. `None` means shutdown cut it mid-stream: the
            // client sees the connection close, which is how a truncated chunked
            // body is distinguished from a complete one (RFC 9112 §7.1).
            let mut producer_failed = false
            match
              @async.handle_cancellation(async fn() {
                produce(sink) catch {
                  _ => producer_failed = true
                }
              }) {
              None => ()
              Some(_) =>
                // A producer that failed leaves the framing unterminated. The
                // terminating zero chunk is the only clean-end signal on the
                // wire, so writing it would present a truncated body as
                // complete; the connection close is what tells the peer.
                if producer_failed {
                  self.transport.close()
                } else {
                  @async.protect_from_cancel(async fn() {
                    sink.finish() catch {
                      _ => ()
                    }
                  })
                }
            }
          } else {
            let sink = RawSink::new(self.transport)
            ignore(
              @async.handle_cancellation(async fn() {
                produce(sink) catch {
                  _ => ()
                }
              }),
            )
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

///|
/// A sink for a stream whose length the response already declared.
///
/// The head carries `Content-Length: declared`, so the body must be exactly
/// that many bytes. Bytes past the declaration are dropped: the peer counts
/// bytes, and a body longer than the declared length is a framing violation
/// it cannot recover from. `written` lets the driver notice a body that came
/// up short.
///
/// This sink is deliberately not shared with the HTTP/2 and HTTP/3 drivers:
/// it writes straight to the transport, which bypasses the HTTP/2 flow
/// control and the connection write lock.
priv struct SizedSink {
  transport : &Transport
  declared : Int64
  mut written : Int64
  mut failed : Bool
}

///|
fn SizedSink::new(transport : &Transport, declared : Int64) -> SizedSink {
  { transport, declared, written: 0, failed: false, }
}

///|
impl @web.BodySink for SizedSink with fn write(self, data) {
  if self.failed || data.length() == 0 {
    return
  }
  let remaining = self.declared - self.written
  if remaining <= 0 {
    // Past the declared length: the extra bytes are dropped, and the
    // mismatch is recorded.
    self.failed = true
    return
  }
  let available = data.length().to_int64()
  let take = if available < remaining { available } else { remaining }
  if take < available {
    self.failed = true
  }
  self.transport.write_all(data[:take.to_int()])
  self.written = self.written + take
}

///|
impl @web.BodySink for SizedSink with fn end(_self) {

}
