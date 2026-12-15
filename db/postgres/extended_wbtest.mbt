///|
/// Parse the parameter values out of an encoded `Bind` message.
///
/// The encoding under test is the text-format one: portal and statement names,
/// a zero format-code count, a parameter count, then each length-prefixed
/// value. Returns `None` for a SQL NULL (length -1).
fn bind_params(msg : Bytes) -> Array[String?] {
  // Skip the message type byte and the four-byte length.
  let p = msg[5:]
  let mut pos = 0
  // portal, then statement, each NUL-terminated.
  for _ in 0..<2 {
    while p[pos] != 0 {
      pos = pos + 1
    }
    pos = pos + 1
  }
  let format_count = (p[pos].to_int() << 8) | p[pos + 1].to_int()
  pos = pos + 2 + format_count * 2
  let count = (p[pos].to_int() << 8) | p[pos + 1].to_int()
  pos = pos + 2
  let out = []
  for _ in 0..<count {
    let len = (p[pos].to_int() << 24) |
      (p[pos + 1].to_int() << 16) |
      (p[pos + 2].to_int() << 8) |
      p[pos + 3].to_int()
    pos = pos + 4
    if len < 0 {
      out.push(None)
    } else {
      out.push(Some(@utf8.decode_lossy(p[pos:pos + len])))
      pos = pos + len
    }
  }
  out
}

///|
/// A `Blob` parameter must travel as `bytea` text: `\x` followed by lowercase
/// hex, because the Bind parameter format is text. Sending the raw bytes is not
/// the text form of `bytea`; a server that stores what was sent would persist
/// the wrong value, and the read side would decode those bytes as hex digits.
test "a Bytes parameter is encoded as bytea hex text" {
  let out = @buffer.Buffer()
  // NUL, 'A' (0x41), backslash (0x5c): the bytes that a text protocol would
  // truncate or mangle if they were sent raw.
  encode_bind(out, "", "", [Bytes(b"\x00\x41\x5c")])
  let params = bind_params(out.to_bytes())
  assert_eq(params.length(), 1)
  match params[0] {
    Some(text) => {
      assert_eq(text, "\\x00415c")
      // The encoder and the reader agree: the text decodes to the same bytes.
      match decode_bytea(text) {
        Some(bytes) => assert_eq(bytes, b"\x00\x41\x5c")
        None => fail("decode_bytea rejected the encoder's output")
      }
    }
    None => fail("Bytes parameter was encoded as NULL")
  }
}

///|
/// Text, integer, float, and boolean parameters keep their existing text
/// encoding; only the binary form changes.
test "the non-binary parameters keep their text form" {
  let out = @buffer.Buffer()
  encode_bind(out, "", "", [Null, Text("a"), Int(7L), Float(1.5), Bool(true)])
  let params = bind_params(out.to_bytes())
  assert_eq(params, [None, Some("a"), Some("7"), Some("1.5"), Some("t")])
}

///|
test "Bind preserves the sign of floating point zero" {
  let negative_zero = 0x8000000000000000UL.reinterpret_as_double()
  let out = @buffer.Buffer()
  encode_bind(out, "", "", [
    Float(negative_zero),
    Float(0.0),
    Float(-1.25),
    Float(0x7ff0000000000000UL.reinterpret_as_double()),
    Float(0xfff0000000000000UL.reinterpret_as_double()),
    Float(0x7ff8000000000000UL.reinterpret_as_double()),
  ])
  assert_eq(bind_params(out.to_bytes()), [
    Some("-0"),
    Some("0"),
    Some("-1.25"),
    Some("Infinity"),
    Some("-Infinity"),
    Some("NaN"),
  ])
}
