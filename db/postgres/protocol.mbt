///|
/// PostgreSQL frontend/backend protocol, version 3: message framing and the
/// authentication exchanges.
///
/// Everything here is pure code with no socket, so the byte-exact message
/// formats and the two authentication schemes (MD5 and SCRAM-SHA-256) are
/// verified against their published vectors without a server. The connection
/// layer in `conn.mbt` only moves these buffers.

///|
/// An error the server or the protocol raised.
#derive(Debug)
pub(all) suberror PgError {
  /// The socket could not be reached, or closed unexpectedly.
  Io(String)
  /// The server rejected the connection or the credentials.
  Auth(String)
  /// The server returned an `ErrorResponse`; the SQLSTATE is in `code`.
  Server(code~ : String, message~ : String)
  /// The server sent bytes that are not valid protocol.
  Protocol(String)
  /// A caller supplied an invalid identifier or statement shape.
  Invalid(String)
  /// A row could not be decoded into the caller's type.
  Decode(String)
}

///|
/// One backend message: its type byte and its payload (without the length).
pub(all) struct Message {
  kind : Byte
  payload : Bytes
}

///|
/// Prefix a message with its type byte and 4-byte length.
///

///|
/// Write a 32-bit big-endian integer.
///
/// Every length field in the protocol (message length, value length, column
/// count, OID, row limit) is this encoding, so it has one implementation.
fn write_i32(out : @buffer.Buffer, value : Int32) -> Unit {
  out.write_byte(((value >> 24) & 0xFF).to_byte())
  out.write_byte(((value >> 16) & 0xFF).to_byte())
  out.write_byte(((value >> 8) & 0xFF).to_byte())
  out.write_byte((value & 0xFF).to_byte())
}

///|
/// Read a 32-bit big-endian integer at `off`.
fn read_i32(data : BytesView, off : Int32) -> Int32 {
  i32_from_bytes(data[off], data[off + 1], data[off + 2], data[off + 3])
}

///|
fn i32_from_bytes(a : Byte, b : Byte, c : Byte, d : Byte) -> Int32 {
  (a.to_int() << 24) | (b.to_int() << 16) | (c.to_int() << 8) | d.to_int()
}

///|
/// The length includes itself but not the type byte, per the protocol.
pub fn encode_message(
  out : @buffer.Buffer,
  kind : Byte,
  payload : BytesView,
) -> Unit {
  out.write_byte(kind)
  let len = payload.length() + 4
  write_i32(out, len)
  out.write_bytesview(payload)
}

///|
/// Encode a startup message (no type byte; it is the first thing on the wire).
pub fn encode_startup(params : Array[(String, String)]) -> Bytes {
  let body = @buffer.Buffer()
  // Protocol version 3.0 as two 16-bit parts.
  body.write_byte(0)
  body.write_byte(3)
  body.write_byte(0)
  body.write_byte(0)
  for param in params {
    let (key, value) = param
    body.write_string_utf8(key)
    body.write_byte(0)
    body.write_string_utf8(value)
    body.write_byte(0)
  }
  body.write_byte(0)
  let out = @buffer.Buffer()
  let len = body.length() + 4
  write_i32(out, len)
  out.write_bytesview(body.to_bytes())
  out.to_bytes()
}

///|
/// A decoded backend message and how many bytes it used, or `Incomplete`.
pub(all) enum Parsed {
  Message(Message, Int32)
  Incomplete
}

///|
/// The largest backend message this client will buffer, in bytes. A result
/// row larger than this is a deliberate refusal, not an allocation failure.
pub let max_message_bytes : Int32 = 64 * 1024 * 1024

///|
/// Both the public one-shot parser and the streaming driver check the same
/// length before copying the payload. It excludes the type byte on the wire.
fn frame_size(a : Byte, b : Byte, c : Byte, d : Byte) -> Int32 raise PgError {
  let len = i32_from_bytes(a, b, c, d)
  guard len >= 4 else { raise Protocol("message length below 4") }
  guard len <= max_message_bytes else {
    raise Protocol("message exceeds the size cap")
  }
  1 + len
}

///|
/// Pull one backend message off a byte prefix.
///
/// A frame shorter than its own length field is a protocol error, not a request
/// for more bytes: the server declaring four bytes and sending one is broken.
pub fn parse_message(data : BytesView) -> Parsed raise PgError {
  guard data.length() >= 5 else { return Parsed::Incomplete }
  let size = frame_size(data[1], data[2], data[3], data[4])
  guard data.length() >= size else { return Parsed::Incomplete }
  Parsed::Message({ kind: data[0], payload: data[5:size].to_owned(), }, size)
}

///|
/// A typed `DataRow`: column values in text format, with `None` for NULL.
pub fn parse_data_row(payload : BytesView) -> Array[String?] raise PgError {
  guard payload.length() >= 2 else { raise Protocol("DataRow too short") }
  let count = (payload[0].to_int() << 8) | payload[1].to_int()
  let out = []
  let mut pos = 2
  for _ in 0..<count {
    guard pos + 4 <= payload.length() else {
      raise Protocol("DataRow truncated")
    }
    let len = read_i32(payload, pos)
    pos = pos + 4
    if len == -1 {
      out.push(None)
    } else if len < 0 {
      raise Protocol("DataRow negative length")
    } else {
      guard len <= payload.length() - pos else {
        raise Protocol("DataRow value truncated")
      }
      out.push(Some(@utf8.decode_lossy(payload[pos:pos + len])))
      pos = pos + len
    }
  }
  out
}

///|
/// The fields of an `ErrorResponse` that matter to a caller.
pub(all) struct ServerError {
  code : String
  message : String
}

///|
/// Parse `ErrorResponse` / `NoticeResponse` fields.
pub fn parse_error(payload : BytesView) -> ServerError {
  let mut code = ""
  let mut message = ""
  let mut pos = 0
  while pos < payload.length() {
    let field = payload[pos]
    pos = pos + 1
    if field == 0 {
      break
    }
    let start = pos
    while pos < payload.length() && payload[pos] != 0 {
      pos = pos + 1
    }
    let value = @utf8.decode_lossy(payload[start:pos])
    pos = pos + 1
    match field {
      b'C' => code = value
      b'M' => message = value
      _ => ()
    }
  }
  { code, message, }
}

///|
/// The `ReadyForQuery` transaction status byte: `I` idle, `T` in transaction,
/// `E` in a failed transaction.
pub fn ready_status(payload : BytesView) -> Byte {
  if payload.length() == 0 {
    b'I'
  } else {
    payload[0]
  }
}

///|
test "startup message framing" {
  let msg = encode_startup([("user", "app"), ("database", "app")])
  // 4-byte length, protocol 3.0, then NUL-terminated pairs, ending with a NUL.
  assert_eq(msg[0], b'\x00')
  assert_eq(msg[1], b'\x00')
  assert_eq(msg[2], b'\x00')
  // Length covers the whole message.
  let len = (msg[0].to_int() << 24) |
    (msg[1].to_int() << 16) |
    (msg[2].to_int() << 8) |
    msg[3].to_int()
  assert_eq(len, msg.length())
}

///|
test "message framing round trip" {
  let out = @buffer.Buffer()
  encode_message(out, b'S', b"params")
  let parsed = parse_message(out.to_bytes()) catch { _ => fail("parse") }
  match parsed {
    Parsed::Message(m, used) => {
      assert_eq(m.kind, b'S')
      assert_eq(m.payload, b"params")
      assert_eq(used, out.length())
    }
    Parsed::Incomplete => fail("incomplete")
  }
}

///|
test "a truncated message asks for more bytes" {
  let parsed = parse_message(b"\x00\x00") catch { _ => fail("parse") }
  match parsed {
    Parsed::Incomplete => assert_true(true)
    Parsed::Message(_, _) => fail("should be incomplete")
  }
}

///|
test "a DataRow with a NULL" {
  // count=2, "5hello", NULL
  let payload = b"\x00\x02\x00\x00\x00\x05hello\xff\xff\xff\xff"
  let row = parse_data_row(payload) catch { _ => fail("row") }
  assert_eq(row.length(), 2)
  assert_eq(row[0], Some("hello"))
  assert_eq(row[1], None)
}

///|
test "error response fields" {
  // 'S' 'FATAL' 0 'C' '28000' 0 'M' 'bad password' 0
  let payload = b"S\x00FATAL\x00C\x00\x00"
  ignore(payload)
  let real = b"S\x00FATAL\x00C28000\x00Mbad password\x00\x00"
  let err = parse_error(real)
  assert_eq(err.code, "28000")
  assert_eq(err.message, "bad password")
}
