///|
/// Errors produced while framing a message body.
#derive(Debug, Eq)
pub(all) suberror BodyError {
  /// A `Content-Length` header was not a valid decimal length.
  BadLength(String)
  /// A chunk size line was not valid hexadecimal.
  BadChunkSize(String)
  /// The body exceeded the configured cap.
  TooLarge(limit~ : Int64, got~ : Int64)
  /// Headers framed the body in two conflicting ways.
  ConflictingFraming(String)
}

///|
/// How a message body's length is determined (RFC 9112 §6).
#derive(Eq, Debug)
pub(all) enum Framing {
  /// No body: requests without `Content-Length` or `Transfer-Encoding`.
  None
  /// Exactly `n` bytes follow.
  Length(Int64)
  /// Chunked transfer coding.
  Chunked
  /// The body runs until the peer closes (responses only).
  CloseDelimited
}

///|
/// Decide the framing of a body from its headers.
///
/// This rejects messages that carry both `Content-Length` and
/// `Transfer-Encoding`, the ambiguity that request smuggling exploits.
pub fn framing_of(
  headers : Headers,
  is_request~ : Bool,
) -> Framing raise BodyError {
  // RFC 9112 §6.1: multiple `Transfer-Encoding` fields are equivalent to one
  // field holding the comma-separated list. Reading only the first field would
  // let `Transfer-Encoding: chunked` + `Transfer-Encoding: identity` desync a
  // proxy that joins the two, so join them here.
  let te_fields = headers.get_all("Transfer-Encoding")
  let te : String? = if te_fields.is_empty() {
    None
  } else {
    Some(te_fields.join(", "))
  }
  let cl = headers.get("Content-Length")
  // Duplicate `Content-Length` fields with different values are the classic
  // CL.CL desync: two proxies can disagree about where the body ends. Reject
  // outright rather than pick one.
  let cl_fields = headers.get_all("Content-Length")
  let cl = match cl_fields {
    [] => cl
    [single] => Some(single)
    _ => {
      // Identical duplicates are redundant but unambiguous; differing ones are
      // CL.CL desync and must be rejected.
      let first = cl_fields[0]
      let mut same = true
      for v in cl_fields {
        if v != first {
          same = false
        }
      }
      if same {
        Some(first)
      } else {
        raise ConflictingFraming("duplicate Content-Length fields differ")
      }
    }
  }
  match (te, cl) {
    (Some(_), Some(_)) =>
      raise ConflictingFraming("both Transfer-Encoding and Content-Length")
    (Some(codings), None) => {
      let list = split_list(codings)
      if list.is_empty() {
        raise ConflictingFraming("empty Transfer-Encoding")
      }
      // `chunked` must be the final coding, and it must be the only one:
      // `gzip, chunked` means "chunked, then gunzip", which this framework does
      // not implement. Accepting it and decoding only the chunking would
      // silently hand the handler gzip bytes.
      if list.length() == 1 && ascii_eq_ignore_case(list[0], "chunked") {
        Framing::Chunked
      } else if is_request {
        raise ConflictingFraming("unsupported transfer coding sequence")
      } else {
        Framing::CloseDelimited
      }
    }
    (None, Some(value)) => {
      let trimmed = value.trim()
      let mut ok = trimmed.length() > 0
      for c in trimmed {
        if c < '0' || c > '9' {
          ok = false
        }
      }
      if !ok {
        raise BadLength(value)
      }
      let n = @string.parse_int64(trimmed, radix=10) catch {
        _ => raise BadLength(value)
      }
      if n == 0 {
        Framing::None
      } else {
        Framing::Length(n)
      }
    }
    (None, None) =>
      if is_request {
        Framing::None
      } else {
        Framing::CloseDelimited
      }
  }
}

///|
/// The result of a chunked decode over a byte prefix.
pub(all) enum Chunked {
  /// A complete chunked body; the value is the decoded bytes and bytes consumed.
  Done(Bytes, Int32)
  /// More input is needed. The payload is the bytes of complete chunks decoded
  /// from the prefix so far, and the count consumed: a caller that feeds more
  /// data consumes that prefix and re-frames from the new start. Without the
  /// progress a large first chunk was re-decoded from offset 0 forever.
  Incomplete(Bytes, Int32)
}

///|
/// The most bytes a trailer section may occupy before its terminating empty
/// line. Aligned with the 8 KiB header-line limit: trailers are header-shaped
/// and a peer must not be able to grow the buffer without bound by never
/// sending the empty line.
let max_trailer_bytes : Int32 = 8192

///|
/// The most bytes a chunk size line (including any extension) may occupy.
let max_chunk_line_bytes : Int32 = 8192

///|
/// Decode a chunked body from a byte prefix.
///
/// `max_body` caps the decoded size; a peer that exceeds it gets `TooLarge` before
/// the whole body is buffered.
pub fn decode_chunked(
  buf : BytesView,
  max_body~ : Int64,
) -> Chunked raise BodyError {
  let out = @buffer.Buffer()
  let mut i = 0
  let mut chunk_start = 0
  // Cap the framing metadata. A size line or trailer section with no CRLF would
  // otherwise make the caller keep refilling while the connection buffer grows
  // without bound (and re-scan it per refill): a slow, unauthenticated DoS.
  for ;; {
    // Where this chunk begins. `Incomplete` returns this offset, never a point
    // inside a size line or a chunk's data: the caller consumes only whole
    // chunks, so the next call always restarts on a size line.
    chunk_start = i
    let line_end = match find_crlf(buf, i) {
      Some(j) => j
      None => {
        // A size line with no CRLF must not grow without bound while the caller
        // waits: the same 8 KiB header-line limit applies here.
        guard buf.length() - i <= max_chunk_line_bytes else {
          raise BadChunkSize("chunk size line too long")
        }
        return Incomplete(out.to_bytes(), chunk_start)
      }
    }
    guard line_end - i <= max_chunk_line_bytes else {
      raise BadChunkSize("chunk size line too long")
    }
    let size_line = buf[i:line_end]
    let semi = match size_line.find(b";") {
      Some(j) => j
      None => size_line.length()
    }
    let size_text = trim_ascii(size_line[:semi])
    guard size_text.length() > 0 else {
      raise BadChunkSize(@utf8.decode_lossy(size_line))
    }
    let size = match parse_hex(@utf8.decode_lossy(size_text)) {
      Some(n) => n
      None => raise BadChunkSize(@utf8.decode_lossy(size_line))
    }
    i = line_end + 2
    if size == 0 {
      // Trailer section: read until an empty line. Bound the whole section, not
      // just one line: a peer that sends complete trailer lines forever without
      // the terminating empty line would otherwise keep the buffer growing while
      // the caller consumes nothing (the returned offset never advances past the
      // section).
      let trailer_start = i
      for ;; {
        let trailer_end = match find_crlf(buf, i) {
          Some(j) => j
          None => {
            guard buf.length() - trailer_start <= max_trailer_bytes else {
              raise BadChunkSize("trailer section too long")
            }
            return Incomplete(out.to_bytes(), chunk_start)
          }
        }
        guard trailer_end - trailer_start <= max_trailer_bytes else {
          raise BadChunkSize("trailer section too long")
        }
        if trailer_end == i {
          i = i + 2
          return Done(out.to_bytes(), i)
        }
        i = trailer_end + 2
      }
    }
    // A chunk larger than Int32 would truncate and mangle framing (the low
    // 32 bits of 0x1_0000_0000 are 0, which reads as a terminator). Reject it
    // rather than mis-frame.
    if size > 0x7FFF_FFFFL {
      raise BadChunkSize("chunk larger than supported maximum")
    }
    // Do the size arithmetic in Int64. `i` and `size` are each within Int32
    // range, but `i + size.to_int()` can wrap to a negative Int32, which both
    // bypasses the bounds guard below and then panics at the slice — a single
    // unauthenticated chunked request could abort the whole process.
    // Enforce the cap before waiting for the bytes. Checking `TooLarge` only
    // after a chunk is buffered made an oversized chunk look `Incomplete`
    // forever, because the bounds guard below fires first; the server loop then
    // refilled until EOF and reported a bad frame instead of 413.
    guard out.length().to_int64() + size <= max_body else {
      raise TooLarge(limit=max_body, got=out.length().to_int64() + size)
    }
    let need64 = i.to_int64() + size
    if need64 + 2L > buf.length().to_int64() {
      return Incomplete(out.to_bytes(), chunk_start)
    }
    let need = need64.to_int()
    out.write_bytesview(buf[i:need])
    guard out.length().to_int64() <= max_body else {
      raise TooLarge(limit=max_body, got=out.length().to_int64())
    }
    if buf[need] != b'\r' || buf[need + 1] != b'\n' {
      raise BadChunkSize("chunk missing trailing CRLF")
    }
    i = need + 2
  }
}

///|
/// Trim leading and trailing ASCII spaces and tabs from a byte view.
fn trim_ascii(bytes : BytesView) -> BytesView {
  let mut start = 0
  let mut end = bytes.length()
  while start < end && (bytes[start] == b' ' || bytes[start] == b'\t') {
    start = start + 1
  }
  while end > start && (bytes[end - 1] == b' ' || bytes[end - 1] == b'\t') {
    end = end - 1
  }
  bytes[start:end]
}

///|
fn find_crlf(buf : BytesView, from : Int32) -> Int32? {
  let mut i = from
  while i + 1 < buf.length() {
    if buf[i] == b'\r' && buf[i + 1] == b'\n' {
      return Some(i)
    }
    i = i + 1
  }
  None
}

///|
/// Parse a hexadecimal chunk size, accepting 0-9, a-f, A-F.
pub fn parse_hex(text : StringView) -> Int64? {
  if text.length() == 0 || text.length() > 15 {
    return None
  }
  let mut acc : Int64 = 0
  for c in text {
    let digit = match c {
      '0'..<='9' => c.to_int().to_int64() - '0'.to_int().to_int64()
      'a'..<='f' => c.to_int().to_int64() - 'a'.to_int().to_int64() + 10
      'A'..<='F' => c.to_int().to_int64() - 'A'.to_int().to_int64() + 10
      _ => return None
    }
    acc = acc * 16 + digit
  }
  Some(acc)
}

///|
/// Write a byte run as one chunk.
pub fn encode_chunk(buf : @buffer.Buffer, data : BytesView) -> Unit {
  buf.write_string_utf8(int_to_hex(data.length().to_int64()))
  buf.write_string_utf8("\r\n")
  buf.write_bytesview(data)
  buf.write_string_utf8("\r\n")
}

///|
/// Write the terminating zero chunk.
pub fn encode_last_chunk(buf : @buffer.Buffer) -> Unit {
  buf.write_string_utf8("0\r\n\r\n")
}

///|
fn int_to_hex(n : Int64) -> String {
  if n == 0 {
    return "0"
  }
  let digits = "0123456789abcdef"
  let mut acc = ""
  let mut v = n
  while v > 0 {
    let d = (v % 16).to_int()
    acc = digits[d:d + 1].to_owned() + acc
    v = v / 16
  }
  acc
}

///|
test "framing from headers" {
  let h = Headers::new()
  assert_eq(framing_of(h, is_request=true), Framing::None)
  h.add("Content-Length", "42")
  assert_eq(framing_of(h, is_request=true), Framing::Length(42))
}

///|
test "framing conflict rejected" {
  let h = Headers::new()
  h.add("Content-Length", "5")
  h.add("Transfer-Encoding", "chunked")
  let r = Ok(framing_of(h, is_request=true)) catch {
    BodyError::ConflictingFraming(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "chunked decode" {
  let raw = b"5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"
  match decode_chunked(raw, max_body=1024) {
    Done(body, consumed) => {
      assert_eq(body, b"hello world")
      assert_eq(consumed, raw.length())
    }
    Incomplete(_, _) => fail("expected complete")
  }
}

///|
test "chunked decode incomplete" {
  let raw = b"5\r\nhel"
  match decode_chunked(raw, max_body=1024) {
    Incomplete(_, _) => ()
    Done(_, _) => fail("expected incomplete")
  }
}

///|
test "chunked decode rejects oversize" {
  let raw = b"10\r\n0123456789abcdef\r\n0\r\n\r\n"
  let r = Ok(decode_chunked(raw, max_body=8)) catch {
    BodyError::TooLarge(..) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "chunk extension ignored" {
  let raw = b"3;ext=1\r\nabc\r\n0\r\n\r\n"
  match decode_chunked(raw, max_body=1024) {
    Done(body, _) => assert_eq(body, b"abc")
    Incomplete(_, _) => fail("expected complete")
  }
}

///|
test "huge chunk size is incomplete, never an Int overflow" {
  // 0x7fffffff is within the supported maximum but, added to the byte offset,
  // would wrap to a negative Int32 and previously reach a slice that aborts the
  // process. With a cap large enough to admit it, it must report Incomplete
  // because the bytes are absent, not abort.
  match decode_chunked(b"7fffffff\r\n", max_body=0x7fff_ffffL) {
    Incomplete(_, _) => ()
    Done(_, _) => fail("expected incomplete")
  }
  // Under a small cap the same chunk is over-limit: 413, not "wait forever".
  let too_big = Ok(decode_chunked(b"7fffffff\r\n", max_body=1024)) catch {
    BodyError::TooLarge(..) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match too_big {
      Err(_) => true
      Ok(_) => false
    },
  )
  // Just above the supported maximum is rejected outright.
  let r = Ok(decode_chunked(b"80000000\r\n", max_body=1024)) catch {
    BodyError::BadChunkSize(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
  // A 15-digit size that parses but exceeds the maximum is rejected, not run.
  let r2 = Ok(decode_chunked(b"7fffffffffffff\r\n", max_body=1024)) catch {
    BodyError::BadChunkSize(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r2 {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "hex" {
  assert_eq(parse_hex("0"), Some(0))
  assert_eq(parse_hex("ff"), Some(255))
  assert_eq(parse_hex("FF"), Some(255))
  assert_eq(parse_hex("zz"), None)
  assert_eq(int_to_hex(255), "ff")
  assert_eq(int_to_hex(0), "0")
}

///|
test "encode chunk" {
  let buf = @buffer.Buffer()
  encode_chunk(buf, b"hi")
  encode_last_chunk(buf)
  assert_eq(@utf8.decode(buf.to_bytes()), "2\r\nhi\r\n0\r\n\r\n")
}

///|
test "multiple Transfer-Encoding fields are joined, not truncated" {
  let h = Headers::new()
  h.add("Transfer-Encoding", "chunked")
  h.add("Transfer-Encoding", "identity")
  // Joined this is `chunked, identity`, which has an unsupported coding after
  // chunked: a request with that sequence must be rejected, not silently run
  // with only the first field decoded.
  let r = Ok(framing_of(h, is_request=true)) catch { _ => Err(()) }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "duplicate Content-Length that differ is rejected" {
  let h = Headers::new()
  h.add("Content-Length", "5")
  h.add("Content-Length", "6")
  let r = Ok(framing_of(h, is_request=true)) catch { _ => Err(()) }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "identical duplicate Content-Length is accepted" {
  let h = Headers::new()
  h.add("Content-Length", "5")
  h.add("Content-Length", "5")
  assert_eq(framing_of(h, is_request=true), Framing::Length(5L))
}

///|
/// A trailer section that never ends must not grow without bound: once the
/// complete trailer lines exceed the cap, decoding fails rather than returning
/// Incomplete forever.
test "an unterminated trailer section is rejected" {
  let buf = @buffer.Buffer()
  buf.write_string_utf8("0\r\n")
  // Complete CRLF-terminated trailer lines, but never the empty line.
  let mut n = 0
  while n < 200 {
    buf.write_string_utf8("X-Trailer: ")
    buf.write_string_utf8("a".repeat(64))
    buf.write_string_utf8("\r\n")
    n = n + 1
  }
  let raw = buf.to_bytes()
  let r = Ok(decode_chunked(raw, max_body=1024)) catch {
    BodyError::BadChunkSize(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}

///|
test "a normal trailer section is accepted" {
  let raw = b"1\r\na\r\n0\r\nX-Sum: 1\r\n\r\n"
  match decode_chunked(raw, max_body=1024) {
    Done(body, consumed) => {
      assert_eq(body, b"a")
      assert_eq(consumed, raw.length())
    }
    Incomplete(_, _) => fail("expected complete")
  }
}

///|
/// A short, still-incomplete trailer is Incomplete, not an error.
test "a short unterminated trailer is incomplete" {
  let raw = b"0\r\nX-Sum: 1\r\n"
  match decode_chunked(raw, max_body=1024) {
    Incomplete(_, _) => ()
    Done(_, _) => fail("expected incomplete")
  }
}

///|
/// A chunk size line with no CRLF is rejected once it exceeds the line cap.
test "an unterminated chunk size line is rejected" {
  let raw = "a".repeat(9000)
  let r = Ok(decode_chunked(@utf8.encode(raw), max_body=1024)) catch {
    BodyError::BadChunkSize(_) => Err(())
    _ => fail("wrong error")
  }
  assert_true(
    match r {
      Err(_) => true
      Ok(_) => false
    },
  )
}
