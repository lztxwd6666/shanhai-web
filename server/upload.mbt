///|
/// Read a body incrementally, decoding chunk framing and discarding trailer
/// fields. A fixed-length or chunked body must reach its actual boundary;
/// EOF before then is a framing error, not the end of a successful upload.
/// `limit` counts content bytes, not chunk metadata.
pub fn Connection::stream_body(
  self : Connection,
  framing : @http.Framing,
  limit~ : Int64 = default_body_limit,
) -> @web.Payload {
  self.body_payload(framing, limit, None)
}

///|
/// The server passes a single deadline for the whole upload. Direct users of
/// `stream_body` can still control cancellation and deadlines themselves.
fn Connection::body_payload(
  self : Connection,
  framing : @http.Framing,
  limit : Int64,
  deadline : Int64?,
  on_terminal? : (BytesView) -> Unit,
) -> @web.Payload {
  let remaining = match framing {
    @http.Framing::Length(n) => Some(n)
    @http.Framing::None => Some(0L)
    _ => None
  }
  let mut chunk_left = 0
  let mut needs_crlf = false
  let mut decoded = 0L
  let mut metadata = 0L
  // Preserve the buffered reader's eight-times-plus-64KiB budget, now
  // accounting for metadata across refills instead of the current buffer.
  let metadata_limit = if limit > (@int64.MAX_VALUE - 65536L) / 7L {
    @int64.MAX_VALUE
  } else {
    limit * 7L + 65536L
  }
  let read = async fn(max_len : Int32) {
    guard max_len > 0 else {
      raise @http.BodyError::BadLength("read size must be positive")
    }
    let mut want = max_len
    if framing is @http.Framing::Chunked {
      if chunk_left == 0 {
        if needs_crlf {
          while self.buffered() < 2 {
            self.require_chunk_bytes(deadline)
          }
          let view = self.available()
          guard view[0] == b'\r' && view[1] == b'\n' else {
            raise @http.BodyError::BadChunkSize("chunk missing trailing CRLF")
          }
          self.consume(2)
          needs_crlf = false
        }
        let (size, used) = self.next_chunk_prefix(deadline, on_terminal?)
        metadata = metadata + used.to_int64() + (if size > 0 { 2L } else { 0L })
        guard metadata <= metadata_limit else {
          raise @http.BodyError::TooLarge(limit=metadata_limit, got=metadata)
        }
        if size.to_int64() > limit - decoded {
          let got = if decoded > @int64.MAX_VALUE - size.to_int64() {
            @int64.MAX_VALUE
          } else {
            decoded + size.to_int64()
          }
          raise @http.BodyError::TooLarge(limit~, got~)
        }
        self.consume(used)
        if size == 0 {
          return None
        }
        chunk_left = size
        needs_crlf = true
        decoded = decoded + size.to_int64()
      }
      want = min_i32(want, chunk_left)
    }
    if self.buffered() == 0 && !self.fill_body(deadline) {
      match framing {
        @http.Framing::Chunked =>
          raise @http.BodyError::BadChunkSize("unexpected EOF in chunk data")
        @http.Framing::Length(_) =>
          raise @http.BodyError::BadLength("unexpected EOF in body")
        _ => return None
      }
    }
    let take = min_i32(self.buffered(), want)
    let out = self.available()[:take].to_owned()
    self.consume(take)
    if framing is @http.Framing::Chunked {
      chunk_left = chunk_left - take
    }
    Some(out)
  }
  @web.Payload::new(read~, remaining~, limit=Some(limit))
}

///|
/// Wait only for the remaining budget, not a fresh timeout per read. The
/// handler's processing after the upload is not a network read.
async fn Connection::fill_body(self : Connection, deadline : Int64?) -> Bool {
  guard deadline is Some(until) else { return self.fill() }
  let left = until - @async.now()
  let timeout = @web.HttpError::Status(code=408, message="request timeout")
  guard left > 0 else { raise timeout }
  @async.with_timeout(left.to_int(), async fn() { self.fill() }, error=timeout)
}

///|
async fn Connection::require_chunk_bytes(
  self : Connection,
  deadline : Int64?,
) -> Unit {
  if !self.fill_body(deadline) {
    raise @http.BodyError::BadChunkSize("unexpected EOF in chunk metadata")
  }
}

///|
async fn Connection::next_chunk_prefix(
  self : Connection,
  deadline : Int64?,
  on_terminal? : (BytesView) -> Unit,
) -> (Int32, Int32) {
  for ;; {
    match
      @http.parse_chunk_prefix_with_terminal(self.available(), on_terminal?) {
      Some(prefix) => return prefix
      None => self.require_chunk_bytes(deadline)
    }
  }
}

///|
/// Collect a decoded chunked body under the route cap. The same reader serves
/// buffered and streamed requests, and no input chunk must fit in RAM whole.
pub async fn Connection::read_chunked(
  self : Connection,
  limit~ : Int64 = default_body_limit,
) -> Bytes {
  self.read_buffered_chunked(limit)
}

///|
async fn Connection::read_buffered_chunked(
  self : Connection,
  limit : Int64,
  on_terminal? : (BytesView) -> Unit,
) -> Bytes {
  let cap = if limit < max_buffered_body { limit } else { max_buffered_body }
  self
  .body_payload(@http.Framing::Chunked, cap, None, on_terminal?)
  .read_all(limit=cap)
}
