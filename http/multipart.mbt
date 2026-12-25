///|
/// `multipart/form-data` (RFC 7578) parsing.
///
/// The boundary-delimited framing is the whole job: find the boundary the
/// content type declares, split the body on it, parse each part's headers, and
/// hand the payload back. Limits are mandatory because a form body is
/// attacker-controlled and can claim a million parts.
///
/// This decodes a buffered body. A streaming decoder is Phase 3; the buffered
/// form is what a framework needs first and it keeps the API honest about the
/// memory it uses.
pub(all) struct MultipartLimits {
  /// Maximum number of parts.
  parts : Int32
  /// Maximum bytes in one part's payload.
  part_bytes : Int32
  /// Maximum bytes across all parts.
  total_bytes : Int64
}

///|
/// Named limits, so a caller can change one knob without spelling the rest.
pub fn MultipartLimits::new(
  parts~ : Int32 = default_multipart_limits.parts,
  part_bytes~ : Int32 = default_multipart_limits.part_bytes,
  total_bytes~ : Int64 = default_multipart_limits.total_bytes,
) -> MultipartLimits {
  { parts, part_bytes, total_bytes, }
}

///|
/// The default limits: 100 parts, 2 MiB per part, 8 MiB total.
pub let default_multipart_limits : MultipartLimits = {
  parts: 100,
  part_bytes: 2 * 1024 * 1024,
  total_bytes: 8L * 1024L * 1024L,
}

///|
/// One part of a multipart body.
pub(all) struct Part {
  /// Field name from `Content-Disposition: form-data; name="..."`.
  name : String
  /// Filename, when the part is a file upload.
  filename : String?
  /// Part content type, when declared.
  content_type : String?
  /// The payload bytes.
  data : Bytes
}

///|
/// Multipart errors.
#derive(Debug, Eq)
pub(all) suberror MultipartError {
  /// The content type is not multipart/form-data.
  NotMultipart
  /// The boundary parameter is missing.
  MissingBoundary
  /// The body does not contain the boundary in the expected positions.
  Malformed(String)
  /// A limit was exceeded.
  TooLarge(String)
  /// A part header was unreadable.
  BadPartHeader(String)
}

///|
/// The boundary declared by a `Content-Type` header value, or `None`.
///
/// Accepts both `boundary=xyz` and the quoted `boundary="xyz"` form, since
/// browsers send the quoted one.
pub fn boundary_of(content_type : StringView) -> String? {
  for param in content_type.split(";") {
    let text = param.trim()
    match text.find("=") {
      None => ()
      Some(eq) => {
        let key = text[:eq].trim()
        if ascii_eq_ignore_case(key, "boundary") {
          let raw = text[eq + 1:].trim()
          return Some(strip_quotes(raw).to_owned())
        }
      }
    }
  }
  None
}

///|
fn strip_quotes(s : StringView) -> StringView {
  if s.length() >= 2 && s.has_prefix("\"") && s.has_suffix("\"") {
    s[1:s.length() - 1]
  } else {
    s
  }
}

///|
/// Parse a buffered `multipart/form-data` body.
///
/// `content_type` is the request's header value; the boundary lives there.
pub fn parse(
  body : BytesView,
  content_type : StringView,
  limits~ : MultipartLimits = default_multipart_limits,
) -> Array[Part] raise MultipartError {
  let base = content_type.split(";").next().unwrap_or("").trim()
  guard ascii_eq_ignore_case(base, "multipart/form-data") else {
    raise NotMultipart
  }
  let boundary = match boundary_of(content_type) {
    Some(b) if b.length() > 0 => b
    _ => raise MissingBoundary
  }
  guard body.length().to_int64() <= limits.total_bytes else {
    raise TooLarge("multipart body exceeds \{limits.total_bytes} bytes")
  }
  let opening = @utf8.encode("--" + boundary)
  let delimiter = b"\r\n" + opening
  let bytes = body.to_owned()
  // RFC 2046 §5.1.1: ignore preamble; the delimiter begins a line.
  // A body can begin with the opening directly, which has no leading CRLF.
  let pos = if bytes.length() >= opening.length() &&
    bytes[:opening.length()] == opening {
    Some(0)
  } else {
    find(bytes, 0, delimiter).map(i => i + 2)
  }
  let mut at = match pos {
    Some(i) => i + opening.length()
    None => raise Malformed("opening boundary not found")
  }
  let parts = []
  for ;; {
    // After a boundary comes either "--" (end) or CRLF (a new part).
    if at + 1 < bytes.length() && bytes[at] == b'-' && bytes[at + 1] == b'-' {
      break
    }
    guard at + 1 < bytes.length() &&
      bytes[at] == b'\r' &&
      bytes[at + 1] == b'\n' else {
      raise Malformed("boundary not followed by CRLF")
    }
    at = at + 2
    // Part headers run to a blank line.
    let header_end = match find(bytes, at, b"\r\n\r\n") {
      Some(i) => i
      None => raise Malformed("part headers are unterminated")
    }
    let header_block = bytes[at:header_end]
    at = header_end + 4
    // A part delimiter starts on a new line. A bare boundary token in the
    // middle of an uploaded file is ordinary data. Its framing CRLF belongs
    // to the delimiter, not to the preceding payload.
    let next = match find(bytes, at, delimiter) {
      Some(i) => i
      None => raise Malformed("closing boundary not found")
    }
    guard next - at <= limits.part_bytes else {
      raise TooLarge("part exceeds \{limits.part_bytes} bytes")
    }
    guard parts.length() < limits.parts else {
      raise TooLarge("more than \{limits.parts} parts")
    }
    parts.push(parse_part(header_block, bytes[at:next].to_owned()))
    at = next + delimiter.length()
  }
  parts
}

///|
/// Split disposition parameters on semicolons outside quoted strings.
/// Keep value decoding and multipart framing separate from this scan.
fn disposition_params(value : String) -> Array[StringView] {
  let params = []
  let mut start = 0
  let mut quoted = false
  let mut escaped = false
  for i in 0..<value.length() {
    let c = value.unsafe_get(i)
    if escaped {
      escaped = false
    } else if quoted && c == 92 {
      escaped = true
    } else if c == 34 {
      quoted = !quoted
    } else if !quoted && c == 59 {
      params.push(value[start:i])
      start = i + 1
    }
  }
  params.push(value[start:])
  params
}

///|
/// Decode literal quote and backslash pairs in quoted disposition metadata.
/// Unquoted values, percent text and other characters keep their spelling.
fn disposition_value(raw : StringView) -> String {
  let value = strip_quotes(raw)
  guard value.length() != raw.length() && value.contains("\\") else {
    return value.to_owned()
  }
  let bytes = @utf8.encode(value)
  let out = @buffer.Buffer()
  let mut i = 0
  while i < bytes.length() {
    if bytes[i] == b'\\' &&
      i + 1 < bytes.length() &&
      bytes[i + 1] is (b'\\' | b'"') {
      i += 1
    }
    out.write_byte(bytes[i])
    i += 1
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Build a `Part` from its header block and payload. Exposed so a streaming
/// reader can reuse the header parsing without re-implementing it.
pub fn parse_part(
  headers : BytesView,
  data : Bytes,
) -> Part raise MultipartError {
  let mut name = ""
  let mut filename : String? = None
  let mut content_type : String? = None
  for raw_line in @utf8.decode_lossy(headers).split("\r\n") {
    if raw_line.length() == 0 {
      continue
    }
    let colon = match raw_line.find(":") {
      None => raise BadPartHeader("part header without a colon")
      Some(i) => i
    }
    let key = raw_line[:colon].trim()
    // Trim runs of leading spaces, which the grammar allows.
    let value = raw_line[colon + 1:].trim_start().to_owned()
    if ascii_eq_ignore_case(key, "content-disposition") {
      for param in disposition_params(value) {
        let text = param.trim()
        match text.find("=") {
          None => ()
          Some(eq) => {
            let pkey = text[:eq].trim()
            let pval = text[eq + 1:].trim()
            if ascii_eq_ignore_case(pkey, "name") {
              name = disposition_value(pval)
            } else if ascii_eq_ignore_case(pkey, "filename") {
              filename = Some(disposition_value(pval))
            }
          }
        }
      }
    } else if ascii_eq_ignore_case(key, "content-type") {
      content_type = Some(value)
    }
  }
  guard name.length() > 0 else {
    raise BadPartHeader("part has no form field name")
  }
  { name, filename, content_type, data, }
}

///|
fn find(haystack : BytesView, from : Int32, needle : BytesView) -> Int32? {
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
/// Part lookup helpers, mirroring `Form`.
pub fn part_named(parts : Array[Part], name : StringView) -> Part? {
  for p in parts {
    if p.name == name.to_owned() {
      return Some(p)
    }
  }
  None
}

///|
test "boundary extraction" {
  assert_eq(boundary_of("multipart/form-data; boundary=abc123"), Some("abc123"))
  assert_eq(
    boundary_of("multipart/form-data; boundary=\"quoted boundary\""),
    Some("quoted boundary"),
  )
  assert_eq(boundary_of("multipart/form-data"), None)
}

///|
test "parse one field and one file" {
  let body = b"--X\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nhello\r\n--X\r\nContent-Disposition: form-data; name=\"avatar\"; filename=\"a.png\"\r\nContent-Type: image/png\r\n\r\nPNG\r\n--X--\r\n"
  let parts = parse(body, "multipart/form-data; boundary=X") catch {
    _ => fail("parse failed")
  }
  assert_eq(parts.length(), 2)
  assert_eq(parts[0].name, "title")
  assert_eq(parts[0].data, b"hello")
  assert_eq(parts[0].filename, None)
  assert_eq(parts[1].name, "avatar")
  assert_eq(parts[1].filename, Some("a.png"))
  assert_eq(parts[1].content_type, Some("image/png"))
  assert_eq(parts[1].data, b"PNG")
}

///|
test "the delimiter CRLF is not part of the payload" {
  let body = b"--B\r\nContent-Disposition: form-data; name=\"x\"\r\n\r\nline1\r\nline2\r\n--B--\r\n"
  let parts = parse(body, "multipart/form-data; boundary=B") catch {
    _ => fail("parse")
  }
  assert_eq(parts[0].data, b"line1\r\nline2")
}

///|
test "a non-multipart content type is refused" {
  let r = try {
    ignore(parse(b"", "application/json"))
    false
  } catch {
    MultipartError::NotMultipart => true
    _ => fail("wrong error")
  }
  assert_true(r)
}

///|
test "a missing boundary is refused" {
  let r = try {
    ignore(parse(b"", "multipart/form-data"))
    false
  } catch {
    MultipartError::MissingBoundary => true
    _ => fail("wrong error")
  }
  assert_true(r)
}

///|
test "the part count limit is enforced" {
  let body = @buffer.Buffer()
  for i in 0..<5 {
    body.write_string_utf8(
      "--L\r\nContent-Disposition: form-data; name=\"f\{i}\"\r\n\r\nv\r\n",
    )
  }
  body.write_string_utf8("--L--\r\n")
  let limits : MultipartLimits = {
    parts: 3,
    part_bytes: 1024,
    total_bytes: 1L * 1024L * 1024L,
  }
  let r = try {
    ignore(parse(body.to_bytes(), "multipart/form-data; boundary=L", limits~))
    false
  } catch {
    MultipartError::TooLarge(_) => true
    _ => fail("wrong error")
  }
  assert_true(r)
}

///|
test "part_named finds a field" {
  let body = b"--Z\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\n1\r\n--Z--\r\n"
  let parts = parse(body, "multipart/form-data; boundary=Z") catch {
    _ => fail("parse")
  }
  assert_eq(part_named(parts, "a").map(fn(p) { p.data }), Some(b"1"))
  assert_true(part_named(parts, "missing") is None)
}

///|
test "multipart preserves a semicolon in a quoted display filename" {
  let body = b"--X\r\nContent-Disposition: form-data; name=\"upload\"; filename=\"notes; December.txt\"\r\nContent-Type: text/plain\r\n\r\nmeeting notes\r\n--X--\r\n"
  let parts = parse(body, "multipart/form-data; boundary=X")
  assert_eq(parts.length(), 1)
  assert_eq(parts[0].name, "upload")
  assert_eq(parts[0].filename, Some("notes; December.txt"))
  assert_eq(parts[0].content_type, Some("text/plain"))
  assert_eq(parts[0].data, b"meeting notes")
}

///|
test "buffered multipart keeps a boundary token appearing in the middle of file text" {
  let body = b"--Catalog\r\nContent-Disposition: form-data; name=\"file\"; filename=\"notes.txt\"\r\nContent-Type: text/plain\r\n\r\nmaps--Catalog\r\n\r\n--Catalog--\r\n"
  let parts = parse(body, "multipart/form-data; boundary=Catalog")
  assert_eq(parts.length(), 1)
  assert_eq(parts[0].name, "file")
  assert_eq(parts[0].filename, Some("notes.txt"))
  assert_eq(parts[0].content_type, Some("text/plain"))
  assert_eq(parts[0].data, b"maps--Catalog\r\n")
}

///|
test "multipart decodes quoted display name and filename quote escapes" {
  let body = b"--Q\r\nContent-Disposition: form-data; name=\"book\\\"title\"; filename=\"Field \\\"Notes\\\".txt\"\r\nContent-Type: text/plain\r\n\r\nnotes\r\n--Q--\r\n"
  let parts = parse(body, "multipart/form-data; boundary=Q")
  assert_eq(parts.length(), 1)
  assert_eq(parts[0].name, "book\"title")
  assert_eq(parts[0].filename, Some("Field \"Notes\".txt"))
  assert_eq(parts[0].content_type, Some("text/plain"))
  assert_eq(parts[0].data, b"notes")
}

///|
test "multipart quoted pairs preserve literal backslash, semicolon and percent text" {
  let part = parse_part(
    b"Content-Disposition: form-data; name=\"list\\\\title\"; filename=\"notes; %22 edition.txt\"",
    b"ok",
  )
  assert_eq(part.name, "list\\title")
  assert_eq(part.filename, Some("notes; %22 edition.txt"))
  let plain = parse_part(
    b"Content-Disposition: form-data; name=list; filename=notes%22.txt", b"ok",
  )
  assert_eq(plain.name, "list")
  assert_eq(plain.filename, Some("notes%22.txt"))
}

///|
test "multipart preamble ignores a delimiter named in ordinary prose" {
  let body = b"Upload uses --Catalog\r\n--Catalog\r\nContent-Disposition: form-data; name=\"file\"; filename=\"notes.txt\"\r\nContent-Type: text/plain\r\n\r\nmaps\r\n\r\n--Catalog--\r\n"
  let parts = parse(body, "multipart/form-data; boundary=Catalog")
  assert_eq(parts.length(), 1)
  assert_eq(parts[0].name, "file")
  assert_eq(parts[0].filename, Some("notes.txt"))
  assert_eq(parts[0].data, b"maps\r\n")
}
