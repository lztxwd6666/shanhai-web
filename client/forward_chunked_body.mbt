///|
/// Decode a plain chunked response under the existing transport deadline.
/// The shared HTTP/1 parser owns size lines and trailer framing. Read content
/// directly into the result buffer instead of buffering and copying each
/// complete wire chunk.
async fn receive_forward_chunked_body(
  read : async (Int32) -> Bytes?,
  pending : BytesView,
  max_body_bytes : Int32,
) -> (Bytes, Bytes) raise HttpForwardExchangeError {
  let body = @buffer.Buffer()
  let mut rest = pending
  let mut metadata = 0L
  // Match the HTTP/1 server's aggregate metadata allowance.
  let metadata_limit = max_body_bytes.to_int64() * 7L + 65536L
  for ;; {
    let (size, used, bytes) = receive_forward_chunk_prefix(read, rest)
    metadata += used.to_int64() + (if size > 0 { 2L } else { 0L })
    guard metadata <= metadata_limit else {
      raise Decode(Delivery(InvalidFraming))
    }
    let declared = body.length().to_int64() + size.to_int64()
    guard declared <= max_body_bytes.to_int64() else {
      raise Decode(
        Delivery(BodyLimitExceeded(limit=max_body_bytes.to_int64(), declared~)),
      )
    }
    if size == 0 {
      return (body.to_bytes(), bytes[used:].to_owned())
    }
    let after_chunk = append_forward_body(read, bytes[used:], size, body)
    // Keep a view if CRLF and the next chunk are already buffered.
    let (terminator, unread) = if after_chunk.length() >= 2 {
      (after_chunk[:2], after_chunk[2:])
    } else {
      let (terminator, unread) = receive_forward_body(read, after_chunk, 2)
      (terminator[:], unread[:])
    }
    guard terminator == b"\r\n"[:] else {
      raise Decode(Delivery(InvalidFraming))
    }
    rest = unread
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
