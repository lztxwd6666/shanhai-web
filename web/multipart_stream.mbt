///|
/// Streaming `multipart/form-data` over a `Payload`.
///
/// The buffered parser (`@http.parse`) needs the whole body in memory before it
/// yields the first part. For an upload that is the wrong shape: a large body
/// would need all of it resident, and the first part would wait for the last
/// byte of the body.
///
/// This reader scans the byte stream for the boundary and yields one part at a
/// time, buffering only the current part. Memory is therefore bounded by one
/// part's limit, not the body's size.
///
/// Boundary scanning is the delicate part: a boundary can straddle two reads, so
/// the scanner keeps the last `boundary.length() + 4` bytes as carry-over and
/// never re-scans them until more data arrives.
pub struct MultipartReader {
  payload : Payload
  boundary : Bytes
  limits : @http.MultipartLimits
  /// Bytes read but not yet consumed by the parser.
  mut buffer : @buffer.Buffer
  /// Whether the body has ended.
  mut done : Bool
  /// How many parts have been yielded.
  mut parts_seen : Int32
  /// Total payload bytes yielded across parts.
  mut total : Int64
}

///|
/// Start a streaming parse. `content_type` is the request's header value.
pub fn MultipartReader::new(
  payload : Payload,
  content_type : StringView,
  limits~ : @http.MultipartLimits = @http.default_multipart_limits,
) -> MultipartReader raise @http.MultipartError {
  let base = content_type.split(";").next().unwrap_or("").trim()
  guard @http.ascii_eq_ignore_case(base, "multipart/form-data") else {
    raise @http.MultipartError::NotMultipart
  }
  let boundary = match @http.boundary_of(content_type) {
    Some(b) if b.length() > 0 => b
    _ => raise @http.MultipartError::MissingBoundary
  }
  {
    payload,
    boundary: @utf8.encode(boundary),
    limits,
    buffer: @buffer.Buffer(),
    done: false,
    parts_seen: 0,
    total: 0L,
  }
}

///|
/// Read the next part, or `None` after a closing delimiter is recognized.
/// Premature EOF without the closing delimiter raises `Malformed`.
///
/// The part's payload is fully read before it is returned, bounded by
/// `limits.part_bytes`. For forms where each part is small and the body is
/// large because there are many parts, that keeps memory flat.
pub async fn MultipartReader::next(
  self : MultipartReader,
) -> @http.Part? raise @http.MultipartError {
  self.next_part() catch {
    @http.MultipartError::_ as error => raise error
    @http.BodyError::TooLarge(limit~, got~) =>
      raise @http.MultipartError::TooLarge(
        "request body too large (limit \{limit}, got \{got})",
      )
    _ => raise @http.MultipartError::Malformed("body read failed")
  }
}

///|
/// Keep transport errors distinct until the public caller's boundary.
async fn MultipartReader::next_part(self : MultipartReader) -> @http.Part? {
  if self.done {
    return None
  }
  // The first call must consume the opening `--boundary`. Every later call is
  // already positioned right after the previous part's `CRLF--boundary`, so it
  // only has to tell whether what follows opens another part or closes the body.
  if self.parts_seen == 0 {
    self.consume_opening_boundary()
    if self.done {
      return None
    }
  } else {
    // Make sure the two bytes after the boundary are available.
    while self.buffer.length() < 2 {
      match self.fill() {
        false =>
          raise @http.MultipartError::Malformed("boundary not followed by CRLF")
        true => ()
      }
    }
    let view = self.buffer.to_bytes()
    if view[0] == b'-' && view[1] == b'-' {
      // `--` after the boundary: end of body.
      self.done = true
      return None
    }
    guard view[0] == b'\r' && view[1] == b'\n' else {
      raise @http.MultipartError::Malformed("boundary not followed by CRLF")
    }
    self.consume(2)
  }
  if self.parts_seen >= self.limits.parts {
    raise @http.MultipartError::TooLarge("too many parts")
  }
  let header_block = self.read_until(b"\r\n\r\n")
  let header_end = header_block.length() - 4
  let headers = header_block[:header_end]
  let delimiter = self.delimiter()
  let raw = self.read_until(delimiter)
  // The delimiter already includes the framing CRLF; preceding bytes are data.
  let data = raw[:raw.length() - delimiter.length()]
  if data.length() > self.limits.part_bytes {
    raise @http.MultipartError::TooLarge("part exceeds its byte limit")
  }
  self.total = self.total + data.length().to_int64()
  if self.total > self.limits.total_bytes {
    raise @http.MultipartError::TooLarge("multipart body exceeds its limit")
  }
  self.parts_seen = self.parts_seen + 1
  Some(@http.parse_part(headers, data.to_owned()))
}

///|
/// The delimiter that closes a part: `CRLF--boundary`.
fn MultipartReader::delimiter(self : MultipartReader) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(b"\r\n--")
  out.write_bytesview(self.boundary)
  out.to_bytes()
}

///|
/// The opening delimiter: `--boundary`.
fn MultipartReader::opening(self : MultipartReader) -> Bytes {
  let out = @buffer.Buffer()
  out.write_bytesview(b"--")
  out.write_bytesview(self.boundary)
  out.to_bytes()
}

///|
/// Consume the first complete boundary. EOF alone cannot finish a form.
async fn MultipartReader::consume_opening_boundary(
  self : MultipartReader,
) -> Unit {
  let opening = self.opening()
  let delimiter = self.delimiter()
  let mut stream_start = true
  for ;; {
    let view = self.buffer.to_bytes()
    // Ignore preamble prose. Only the first body byte or a preceding CRLF
    // can begin the opening delimiter, even after discarding earlier bytes.
    let candidate = if stream_start &&
      view.length() >= opening.length() &&
      view[:opening.length()] == opening {
      Some(0)
    } else {
      index_of(view, 0, delimiter).map(i => i + 2)
    }
    match candidate {
      Some(pos) => {
        let after = pos + opening.length()
        // The two bytes after `--boundary` decide whether this is a real
        // delimiter (`--` closes, CRLF opens). If they have not arrived yet,
        // read more rather than skipping a genuine boundary.
        if after + 1 >= view.length() {
          match self.fill() {
            false =>
              raise @http.MultipartError::Malformed(
                "boundary not followed by CRLF",
              )
            true => continue
          }
        }
        if view[after] == b'-' && view[after + 1] == b'-' {
          // Closing boundary: consume it and mark the stream done.
          self.consume(after + 2)
          self.done = true
          return
        }
        if view[after] == b'\r' && view[after + 1] == b'\n' {
          self.consume(after + 2)
          return
        }
        // Not a real boundary; skip past this occurrence.
        self.consume(pos + opening.length())
        stream_start = false
      }
      None => {
        // Keep the tail that could still contain the preceding CRLF and a
        // partial opening delimiter, including its two terminator bytes.
        let keep = delimiter.length() + 2
        let have = self.buffer.length()
        if have > keep {
          self.consume(have - keep)
          stream_start = false
        }
        match self.fill() {
          false =>
            raise @http.MultipartError::Malformed("opening boundary not found")
          true => ()
        }
      }
    }
  }
}

///|
/// Read bytes up to and including `needle`.
async fn MultipartReader::read_until(
  self : MultipartReader,
  needle : Bytes,
) -> Bytes {
  for ;; {
    let view = self.buffer.to_bytes()
    match index_of(view, 0, needle) {
      Some(pos) => {
        let out = view[:pos + needle.length()].to_owned()
        self.consume(pos + needle.length())
        return out
      }
      None => {
        // A part that grows past its limit before the delimiter arrives is a
        // malformed body, and must not buffer without bound.
        if self.buffer.length().to_int64() >
          self.limits.part_bytes.to_int64() + 65536L {
          raise @http.MultipartError::TooLarge("part header or body too large")
        }
        match self.fill() {
          false =>
            raise @http.MultipartError::Malformed("body ended inside a part")
          true => ()
        }
      }
    }
  }
}

///|
/// Append one more read to the buffer. Returns `false` at end of body.
async fn MultipartReader::fill(self : MultipartReader) -> Bool {
  for ;; {
    let chunk = self.payload.read(max_len=16384)
    match chunk {
      None => return false
      Some(data) =>
        if data.length() == 0 {
          // Empty reads are not EOF. Yield before retrying a custom reader.
          @async.pause()
        } else {
          self.buffer.write_bytesview(data)
          return true
        }
    }
  }
}

///|
fn MultipartReader::consume(self : MultipartReader, n : Int32) -> Unit {
  let rest = self.buffer.to_bytes()[n:]
  let fresh = @buffer.Buffer(capacity=rest.length())
  fresh.write_bytesview(rest)
  self.buffer = fresh
}

///|
fn index_of(haystack : BytesView, from : Int32, needle : BytesView) -> Int32? {
  if needle.length() == 0 {
    return Some(from)
  }
  let mut i = from
  while i + needle.length() <= haystack.length() {
    let mut j = 0
    while j < needle.length() && haystack[i + j] == needle[j] {
      j = j + 1
    }
    if j == needle.length() {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
/// Collect all parts on a streaming route. Multipart media, part metadata
/// and parser limits use the same HTTP status mapping as buffered multipart.
/// Transport errors keep their own status (including timeouts and route caps).
pub async fn Request::multipart_stream(
  self : Request,
  limits~ : @http.MultipartLimits = @http.default_multipart_limits,
) -> Array[@http.Part] {
  let payload = match self.body_stream() {
    Some(p) => p
    None =>
      raise HttpError::BadRequest(
        "multipart streaming requires a streaming route",
      )
  }
  let content_type = self.multipart_content_type()
  let reader = MultipartReader::new(payload, content_type, limits~) catch {
    err => raise multipart_http_error(err)
  }
  let parts = []
  for ;; {
    let part = reader.next_part() catch {
      @http.MultipartError::_ as err => raise multipart_http_error(err)
      @http.BodyError::TooLarge(limit~, got~) =>
        raise HttpError::PayloadTooLarge(limit~, got~)
      err => raise err
    }
    match part {
      Some(p) => parts.push(p)
      None => break
    }
  }
  parts
}
