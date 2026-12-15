///|
/// RESP, the Redis serialization protocol.
///
/// This package owns the wire format rather than binding `hiredis`: the protocol
/// is small, and owning it means no C dependency, no `dlopen`, and a client that
/// can run on `wasm` once the runtime's sockets reach it.
///
/// Only the request side is typed on the way out (`*n\r\n$len\r\n...`); replies
/// decode into a `Reply` tree because RESP is recursive (arrays of arrays).
pub struct Command {
  args : Array[Bytes]
}

///|
/// Build a command from its parts.
pub fn Command::new(parts : Array[StringView]) -> Command {
  let args = []
  for p in parts {
    args.push(@utf8.encode(p))
  }
  { args, }
}

///|
/// Build a command from raw byte arguments, for values that are not text.
/// This copies the argument array, so the caller can reuse it without changing
/// the command. The immutable byte values are shared.
pub fn Command::from_bytes(args : Array[Bytes]) -> Command {
  { args: args.copy(), }
}

///|
/// Serialize as a RESP array of bulk strings.
pub fn Command::encode(self : Command) -> Bytes {
  let out = @buffer.Buffer()
  out.write_string_utf8("*")
  out.write_string_utf8(self.args.length().to_string())
  out.write_string_utf8("\r\n")
  for arg in self.args {
    out.write_string_utf8("$")
    out.write_string_utf8(arg.length().to_string())
    out.write_string_utf8("\r\n")
    out.write_bytesview(arg)
    out.write_string_utf8("\r\n")
  }
  out.to_bytes()
}

///|
/// A decoded RESP reply.
#derive(Eq, Debug)
pub(all) enum Reply {
  /// `+OK`
  Simple(String)
  /// `:42`
  Integer(Int64)
  /// `$5\r\nhello`
  Bulk(Bytes)
  /// `$-1`
  Nil
  /// `*2\r\n...`
  Array(Array[Reply])
  /// `-ERR ...`
  Error(String)
}

///|
/// A reply that is not valid RESP.
#derive(Debug, Eq)
pub(all) suberror RespError {
  /// The buffer does not yet hold a complete reply.
  Incomplete
  /// The bytes cannot be a reply.
  Malformed(String)
  /// The server answered with `-ERR`.
  Server(String)
}

///|
/// The outcome of decoding a prefix.
pub(all) enum Decoded {
  /// A reply and how many bytes it consumed.
  Reply(Reply, Int32)
  /// More bytes are needed.
  Incomplete
}

///|
/// Decode one reply from a byte prefix.
pub fn decode(buf : BytesView) -> Decoded raise RespError {
  decode_bounded(buf, 2_147_483_647)
}

///|
/// A connection may impose a smaller limit than the representable buffer
/// length. Every nested reply uses the same budget and absolute offsets.
fn decode_bounded(
  buf : BytesView,
  max_bytes : Int32,
  needed? : Ref[Int32],
) -> Decoded raise RespError {
  match decode_at(buf, 0, max_bytes, needed) {
    Some((reply, used)) =>
      if reply is Reply::Error(message) {
        raise RespError::Server(message)
      } else {
        Decoded::Reply(reply, used)
      }
    None => Decoded::Incomplete
  }
}

///|
/// Decode a reply starting at `at`. Returns the reply and the offset just past it.
fn decode_at(
  buf : BytesView,
  at : Int32,
  max_bytes : Int32,
  needed : Ref[Int32]?,
) -> (Reply, Int32)? raise RespError {
  if at >= buf.length() {
    return None
  }
  let marker = buf[at]
  let line_end = match find_crlf(buf, at + 1) {
    Some(i) => i
    None => return None
  }
  let line = @utf8.decode_lossy(buf[at + 1:line_end])
  let after = line_end + 2
  match marker {
    b'+' => return Some((Reply::Simple(line), after))
    b'-' => return Some((Reply::Error(line), after))
    b':' => {
      let v = @string.parse_int64(line) catch {
        _ => raise RespError::Malformed("bad integer: " + line)
      }
      return Some((Reply::Integer(v), after))
    }
    b'$' => {
      let len = @string.parse_int64(line) catch {
        _ => raise RespError::Malformed("bad bulk length: " + line)
      }
      if len < 0L {
        return Some((Reply::Nil, after))
      }
      // The payload is followed by CRLF. Compare in Int64 before narrowing
      // a length or adding it to an offset.
      if len > (max_bytes - after).to_int64() - 2L {
        raise RespError::Malformed("reply exceeds max_reply_bytes")
      }
      let end = after + len.to_int()
      if end + 2 > buf.length() {
        if needed is Some(hint) {
          hint.val = end + 2
        }
        return None
      }
      return Some((Reply::Bulk(buf[after:end].to_owned()), end + 2))
    }
    b'*' => {
      let count = @string.parse_int64(line) catch {
        _ => raise RespError::Malformed("bad array length: " + line)
      }
      if count < 0L {
        return Some((Reply::Nil, after))
      }
      // Even an empty simple string needs a marker and CRLF.
      if count > ((max_bytes - after) / 3).to_int64() {
        raise RespError::Malformed("reply exceeds max_reply_bytes")
      }
      let items = []
      let mut cursor = after
      for _ in 0..<count.to_int() {
        let (item, next) = match decode_at(buf, cursor, max_bytes, needed) {
          Some(pair) => pair
          None => return None
        }
        items.push(item)
        cursor = next
      }
      return Some((Reply::Array(items), cursor))
    }
    _ => raise RespError::Malformed("unknown reply marker")
  }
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
/// Interpret a reply as a string, or `None` for nil.
pub fn Reply::as_string(self : Reply) -> String? {
  match self {
    Simple(s) => Some(s)
    Bulk(b) => Some(@utf8.decode_lossy(b))
    Integer(n) => Some(n.to_string())
    Nil => None
    Array(_) => None
    Error(_) => None
  }
}

///|
/// Interpret a reply as an integer.
pub fn Reply::as_int(self : Reply) -> Int64? {
  match self {
    Integer(n) => Some(n)
    Bulk(b) =>
      Some(@string.parse_int64(@utf8.decode_lossy(b))) catch {
        _ => None
      }
    Simple(s) => Some(@string.parse_int64(s)) catch { _ => None }
    _ => None
  }
}

///|
/// Interpret a reply as an array, empty for nil.
pub fn Reply::as_array(self : Reply) -> Array[Reply] {
  match self {
    Array(items) => items
    _ => []
  }
}

///|
test "encode a command" {
  let cmd = Command::new(["SET", "k", "v"])
  assert_eq(
    @utf8.decode_lossy(cmd.encode()),
    "*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$1\r\nv\r\n",
  )
}

///|
test "decode simple and integer" {
  match decode(b"+OK\r\n") {
    Decoded::Reply(r, used) => {
      assert_eq(r, Reply::Simple("OK"))
      assert_eq(used, 5)
    }
    Decoded::Incomplete => fail("expected a reply")
  }
  match decode(b":42\r\n") {
    Decoded::Reply(r, _) => assert_eq(r, Reply::Integer(42L))
    Decoded::Incomplete => fail("expected a reply")
  }
}

///|
test "decode bulk and nil" {
  match decode(b"$5\r\nhello\r\n") {
    Decoded::Reply(r, _) => assert_eq(r.as_string(), Some("hello"))
    Decoded::Incomplete => fail("expected a reply")
  }
  match decode(b"$-1\r\n") {
    Decoded::Reply(r, _) => assert_eq(r, Reply::Nil)
    Decoded::Incomplete => fail("expected a reply")
  }
}

///|
test "decode a nested array" {
  match decode(b"*2\r\n$1\r\na\r\n*2\r\n:1\r\n:2\r\n") {
    Decoded::Reply(r, _) => {
      let items = r.as_array()
      assert_eq(items.length(), 2)
      assert_eq(items[0].as_string(), Some("a"))
      assert_eq(items[1].as_array().length(), 2)
    }
    Decoded::Incomplete => fail("expected a reply")
  }
}

///|
test "an incomplete reply asks for more" {
  match decode(b"$5\r\nhel") {
    Decoded::Incomplete => ()
    Decoded::Reply(_, _) => fail("expected incomplete")
  }
}

///|
test "an error reply raises" {
  let r = try {
    ignore(decode(b"-ERR unknown command\r\n"))
    false
  } catch {
    RespError::Server(m) => {
      assert_true(m.contains("unknown command"))
      true
    }
    _ => fail("wrong error")
  }
  assert_true(r)
}

///|
test "a bounded decoder checks declared sizes before buffering the remaining bytes" {
  // Each prefix is from a normal reply: a five-byte value, an array of two
  // simple replies, and an array containing the same five-byte value.
  for
    (prefix, limit) in [(b"$5\r\n", 10), (b"*2\r\n", 9), (b"*1\r\n$5\r\n", 14)] {
    let refused = try {
      ignore(decode_bounded(prefix, limit))
      false
    } catch {
      RespError::Malformed(message) => message.contains("max_reply_bytes")
      _ => false
    }
    assert_true(refused)
    assert_true(decode_bounded(prefix, limit + 1) is Decoded::Incomplete)
  }
}

///|
test "an incomplete bulk reports its absolute end including the trailing CRLF" {
  let wire = b"*2\r\n$5\r\nhello\r\n$3\r\nbye\r\n"
  let needed = Ref(1)
  let cap = wire.length()
  assert_true(decode_bounded(wire[:8], cap, needed~) is Decoded::Incomplete)
  assert_eq(needed.val, b"*2\r\n$5\r\nhello\r\n".length())
  assert_true(decode_bounded(wire[:19], cap, needed~) is Decoded::Incomplete)
  assert_eq(needed.val, cap)
  guard decode_bounded(wire, cap, needed~) is Decoded::Reply(reply, used) else {
    fail("expected complete nested reply")
  }
  assert_eq(used, cap)
  assert_eq(reply, Reply::Array([Reply::Bulk(b"hello"), Reply::Bulk(b"bye")]))
}
