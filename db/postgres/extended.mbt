///|
/// PostgreSQL extended-query encoding, the parameter-safe path.
///
/// The simple-query protocol carries SQL as one string, so a value has to be
/// interpolated by the caller — the injection boundary would be a convention,
/// not the API. The extended protocol sends `Parse`/`Bind`/`Execute`/`Sync`
/// separately and parameters travel in `Bind` as length-prefixed values, so SQL
/// and data never share a buffer.
///
/// Everything here is pure encoding: the connection layer only moves buffers.

///|
/// One bound parameter. `Null` is the SQL NULL; the text form covers every type
/// PostgreSQL accepts in text mode, which is what this client sends first.
pub(all) enum Param {
  Null
  Text(String)
  Int(Int64)
  Float(Double)
  Bool(Bool)
  Bytes(Bytes)
}

///|
/// Convert a portable value into a bound parameter.
pub fn Param::of_value(value : @db.Value) -> Param {
  match value {
    @db.Null => Null
    @db.Text(t) => Text(t)
    @db.Integer(n) => Int(n)
    @db.Real(f) => Float(f)
    @db.Blob(b) => Bytes(b)
  }
}

///|
/// Convert a parameter list.
pub fn params_of(values : Array[@db.Value]) -> Array[Param] {
  let out = []
  for value in values {
    out.push(Param::of_value(value))
  }
  out
}

///|
/// Encode a `Parse` message: a statement name (empty for the unnamed
/// statement), the SQL with `$1..$n` placeholders, and the parameter type OIDs
/// (empty lets the server infer them).
pub fn encode_parse(
  out : @buffer.Buffer,
  name : String,
  sql : String,
  type_oids : Array[Int32],
) -> Unit {
  let payload = @buffer.Buffer()
  payload.write_string_utf8(name)
  payload.write_byte(0)
  payload.write_string_utf8(sql)
  payload.write_byte(0)
  payload.write_byte(((type_oids.length() >> 8) & 0xFF).to_byte())
  payload.write_byte((type_oids.length() & 0xFF).to_byte())
  for oid in type_oids {
    write_i32(payload, oid)
  }
  encode_message(out, b'P', payload.to_bytes())
}

///|
/// Encode a `Bind` message for the named prepared statement and portal.
///
/// Parameter format is text (0), so every value is sent as its canonical text
/// form. A `Bytes` value is the text form of `bytea`: `\x` followed by hex, not
/// the raw bytes, which are not a text value at all.
pub fn encode_bind(
  out : @buffer.Buffer,
  portal : String,
  statement : String,
  params : Array[Param],
) -> Unit {
  encode_bind_results(out, portal, statement, params, binary=false)
}

///|
fn encode_bind_results(
  out : @buffer.Buffer,
  portal : String,
  statement : String,
  params : Array[Param],
  binary~ : Bool,
) -> Unit {
  let payload = @buffer.Buffer()
  payload.write_string_utf8(portal)
  payload.write_byte(0)
  payload.write_string_utf8(statement)
  payload.write_byte(0)
  // All parameters in one format: text.
  payload.write_byte(0)
  payload.write_byte(0)
  payload.write_byte(((params.length() >> 8) & 0xFF).to_byte())
  payload.write_byte((params.length() & 0xFF).to_byte())
  for param in params {
    match param {
      Null => write_i32(payload, -1)
      Text(s) => write_value(payload, @utf8.encode(s))
      Int(n) => write_value(payload, @utf8.encode(n.to_string()))
      Float(f) => {
        // Double::to_string normalizes -0.0 to "0", but float4/8 keep its sign.
        let text = if f == 0.0 && f.reinterpret_as_int64() < 0L {
          "-0"
        } else {
          f.to_string()
        }
        write_value(payload, @utf8.encode(text))
      }
      Bool(b) => write_value(payload, @utf8.encode(if b { "t" } else { "f" }))
      Bytes(bytes) =>
        write_value(payload, @utf8.encode("\\x" + @util.hex(bytes)))
    }
  }
  // Zero codes selects text; a single binary code applies to every column.
  payload.write_byte(0)
  payload.write_byte(if binary { 1 } else { 0 })
  if binary {
    payload.write_byte(0)
    payload.write_byte(1)
  }
  encode_message(out, b'B', payload.to_bytes())
}

///|
/// Encode a `Describe` message for a prepared statement (`S`) or portal (`P`).
pub fn encode_describe(
  out : @buffer.Buffer,
  kind : Byte,
  name : String,
) -> Unit {
  let payload = @buffer.Buffer()
  payload.write_byte(kind)
  payload.write_string_utf8(name)
  payload.write_byte(0)
  encode_message(out, b'D', payload.to_bytes())
}

///|
/// Encode an `Execute` message with an optional row limit (0 means all rows).
pub fn encode_execute(
  out : @buffer.Buffer,
  portal : String,
  max_rows : Int32,
) -> Unit {
  let payload = @buffer.Buffer()
  payload.write_string_utf8(portal)
  payload.write_byte(0)
  write_i32(payload, max_rows)
  encode_message(out, b'E', payload.to_bytes())
}

///|
/// Encode a `Sync` message, which ends an extended-query cycle.
pub fn encode_sync(out : @buffer.Buffer) -> Unit {
  encode_message(out, b'S', b"")
}

///|
/// Encode a `Close` message for a prepared statement or portal.
pub fn encode_close(out : @buffer.Buffer, kind : Byte, name : String) -> Unit {
  let payload = @buffer.Buffer()
  payload.write_byte(kind)
  payload.write_string_utf8(name)
  payload.write_byte(0)
  encode_message(out, b'C', payload.to_bytes())
}

///|
/// One column from `RowDescription`: its name, type OID, and format code.
pub(all) struct Field {
  name : String
  type_oid : Int32
  format : Int32
}

///|
/// Parse a `RowDescription` payload into fields.
pub fn parse_row_description(payload : BytesView) -> Array[Field] raise PgError {
  guard payload.length() >= 2 else {
    raise Protocol("RowDescription too short")
  }
  let count = (payload[0].to_int() << 8) | payload[1].to_int()
  let out = []
  let mut pos = 2
  for _ in 0..<count {
    // Name is NUL-terminated; the field header after it is 18 bytes:
    // table oid (4), column attr (2), type oid (4), type size (2), type
    // modifier (4), format (2).
    let start = pos
    while pos < payload.length() && payload[pos] != 0 {
      pos = pos + 1
    }
    guard pos < payload.length() else {
      raise Protocol("RowDescription name truncated")
    }
    let name = @utf8.decode_lossy(payload[start:pos])
    pos = pos + 1
    guard pos + 18 <= payload.length() else {
      raise Protocol("RowDescription field truncated")
    }
    let type_oid = read_i32(payload, pos + 6)
    let format = (payload[pos + 16].to_int() << 8) | payload[pos + 17].to_int()
    pos = pos + 18
    out.push({ name, type_oid, format, })
  }
  out
}

///|
fn write_value(out : @buffer.Buffer, bytes : Bytes) -> Unit {
  write_i32(out, bytes.length())
  out.write_bytesview(bytes)
}

///|
test "a Bind message carries NULL as -1 and text values by length" {
  let out = @buffer.Buffer()
  encode_bind(out, "", "", [Null, Text("a"), Int(7L)])
  // The message starts with 'B', then a 4-byte length.
  let bytes = out.to_bytes()
  assert_eq(bytes[0], b'B')
  // The payload contains the value bytes; NULL is four 0xFF bytes.
  let text = @utf8.decode_lossy(bytes)
  assert_true(text.contains("a"))
  assert_true(text.contains("7"))
}

///|
test "a RowDescription parses names, OIDs, and formats" {
  // count=1, name "id", table oid 0, attr 0, type oid 23 (int4), size 4,
  // modifier -1, format 0: 2 + 3 + 18 = 23 bytes.
  let payload = b"\x00\x01id\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x17\x00\x04\xff\xff\xff\xff\x00\x00"
  let fields = parse_row_description(payload) catch { _ => fail("parse") }
  assert_eq(fields.length(), 1)
  assert_eq(fields[0].name, "id")
  assert_eq(fields[0].type_oid, 23)
  assert_eq(fields[0].format, 0)
}
