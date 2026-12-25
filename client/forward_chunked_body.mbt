///|
/// Decode a plain chunked response under the existing transport deadline.
/// The shared HTTP/1 parser owns size lines and trailer framing. Read content
/// directly into the result buffer instead of buffering and copying each
/// complete wire chunk.
async fn receive_forward_chunked_body(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
  max_body_bytes : Int32,
  reset_content~ : Bool = false,
) -> (Bytes, Bytes) raise HttpForwardExchangeError {
  let body = @buffer.Buffer()
  // A 205 has no content (RFC 9110 §15.3.6), but unlike a 204, HTTP/1.1
  // still follows the ordinary message framing rules (RFC 9112 §6.3).
  let limit = if reset_content { 0 } else { max_body_bytes }
  let unread = pump_forward_chunked_body(read, pending, limit, part => {
    body.write_bytesview(part)
  }) catch {
    Decode(Delivery(BodyLimitExceeded(..))) if reset_content =>
      raise Decode(Delivery(InvalidFraming))
    err => raise err
  }
  (body.to_bytes(), unread)
}

///|
async fn pump_forward_chunked_body(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
  max_body_bytes : Int32,
  deliver : async (BytesView) -> Unit raise HttpForwardExchangeError,
) -> Bytes raise HttpForwardExchangeError {
  let pull = ForwardChunkPull::new(read, pending, max_body_bytes)
  while pull.next(forward_exchange_chunk_limit) is Some(part) {
    deliver(part)
  }
  pull.pending.to_owned()
}

///|
priv enum ForwardChunkPhase {
  ReadingChunkPrefix
  ReadingChunkData(Int32)
  ReadingChunkTerminator
  LastChunkDone
}

///|
priv struct ForwardChunkPull {
  read : async (Int32) -> Bytes?
  max_body : Int32
  mut pending : BytesView
  mut phase : ForwardChunkPhase
  mut declared : Int64
  mut metadata : Int64
}

///|
fn ForwardChunkPull::new(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
  max_body : Int32,
) -> ForwardChunkPull {
  {
    read,
    max_body,
    pending,
    phase: ReadingChunkPrefix,
    declared: 0L,
    metadata: 0L,
  }
}

///|
async fn ForwardChunkPull::read_prefix(
  self : ForwardChunkPull,
) -> Unit raise HttpForwardExchangeError {
  let (size, used, bytes) = receive_forward_chunk_prefix(
    self.read,
    self.pending,
  )
  self.metadata += used.to_int64() + (if size > 0 { 2L } else { 0L })
  guard self.metadata <= self.max_body.to_int64() * 7L + 65536L else {
    raise Decode(Delivery(InvalidFraming))
  }
  let declared = self.declared + size.to_int64()
  guard declared <= self.max_body.to_int64() else {
    raise Decode(
      Delivery(BodyLimitExceeded(limit=self.max_body.to_int64(), declared~)),
    )
  }
  self.declared = declared
  self.pending = bytes[used:]
  self.phase = if size == 0 { LastChunkDone } else { ReadingChunkData(size) }
}

///|
async fn ForwardChunkPull::next(
  self : ForwardChunkPull,
  limit : Int32,
) -> BytesView? raise HttpForwardExchangeError {
  guard limit > 0 else { raise InvalidReadSize(limit~, got=0) }
  for ;; {
    match self.phase {
      ReadingChunkPrefix => self.read_prefix()
      ReadingChunkData(n) => {
        let want = n.min(limit)
        let part = if self.pending.is_empty() {
          read_forward_chunk(self.read, want)[:]
        } else {
          let take = self.pending.length().min(want)
          let part = self.pending[:take]
          self.pending = self.pending[take:]
          part
        }
        let remaining = n - part.length()
        self.phase = if remaining == 0 {
          ReadingChunkTerminator
        } else {
          ReadingChunkData(remaining)
        }
        return Some(part)
      }
      ReadingChunkTerminator => {
        let (tail, rest) = if self.pending.length() >= 2 {
          (self.pending[:2], self.pending[2:])
        } else {
          let (tail, rest) = receive_forward_body(self.read, self.pending, 2)
          (tail[:], rest[:])
        }
        guard tail == b"\r\n"[:] else { raise Decode(Delivery(InvalidFraming)) }
        self.pending = rest
        self.phase = ReadingChunkPrefix
      }
      LastChunkDone => return None
    }
  }
}

///|
async fn receive_forward_chunk_prefix(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
) -> (Int32, Int32, BytesView) raise HttpForwardExchangeError {
  let mut bytes = pending
  let mut accumulated : @buffer.Buffer? = None
  for ;; {
    let prefix = @http.parse_chunk_prefix(bytes) catch {
      _ => raise Decode(Delivery(InvalidFraming))
    }
    if prefix is Some((size, used)) {
      return (size, used, bytes)
    }
    let buf = match accumulated {
      Some(buf) => buf
      None => {
        let buf = @buffer.from_bytes(bytes)
        accumulated = Some(buf)
        buf
      }
    }
    buf.write_bytesview(read_forward_chunk(read, forward_exchange_chunk_limit))
    bytes = buf.to_bytes()[:]
  }
}
