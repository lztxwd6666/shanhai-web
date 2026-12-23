///|
/// HPACK header blocks (RFC 7541 §6).
///
/// A block is a sequence of field representations, each choosing one of four
/// forms:
///
/// | form | prefix | effect |
/// |---|---|---|
/// | indexed | `1` | emit table entry as-is |
/// | literal, incremental | `01` | emit and add to the dynamic table |
/// | literal, without indexing | `0000` | emit only |
/// | literal, never indexed | `0001` | emit only, never store |
///
/// A decoder owns a dynamic table per connection; a header block is only
/// decodable against the table state the peer's encoder was assuming, so a
/// connection that loses sync must be reset, not recovered.

///|
/// One name/value pair in a header block.
pub(all) struct Field {
  name : String
  value : String
}

///|
/// A dynamic table entry plus its encoded size (RFC 7541 §4.1: name + value +
/// 32 bytes of overhead).
struct Entry {
  name : String
  value : String
}

///|
fn Entry::size(self : Entry) -> Int32 {
  self.name.length() + self.value.length() + 32
}

///|
/// The per-connection HPACK decoder state.
pub struct Decoder {
  /// Newest entry first, matching the wire index order after the static table.
  mut entries : Array[Entry]
  mut size : Int32
  /// The current maximum, set by the peer's table-size updates.
  mut max_size : Int32
  /// The ceiling the application allows (`SETTINGS_HEADER_TABLE_SIZE`).
  limit : Int32
}

///|
/// A 4 KiB table, which is the protocol default.
pub fn Decoder::new(limit~ : Int32 = 4096) -> Decoder {
  { entries: [], size: 0, max_size: limit, limit, }
}

///|
/// Look up a 1-based index across the static table and the dynamic table.
fn Decoder::lookup(self : Decoder, index : Int32) -> Field raise HpackError {
  if index <= 0 {
    raise HpackError::BadIndex
  }
  if index <= static_table.length() {
    let (name, value) = static_table[index - 1]
    return { name, value, }
  }
  let dynamic = index - static_table.length()
  guard dynamic >= 1 && dynamic <= self.entries.length() else {
    raise HpackError::BadIndex
  }
  let entry = self.entries[dynamic - 1]
  { name: entry.name, value: entry.value, }
}

///|
/// Add an entry to the front of the dynamic table, evicting from the back until
/// it fits. An entry larger than the whole table empties it, per RFC 7541 §4.4.
fn Decoder::insert(self : Decoder, name : String, value : String) -> Unit {
  let entry : Entry = { name, value, }
  let entry_size = entry.size()
  if entry_size > self.max_size {
    self.entries = []
    self.size = 0
    return
  }
  self.entries.insert(0, entry)
  self.size = self.size + entry_size
  while self.size > self.max_size {
    let last = self.entries.pop()
    match last {
      Some(e) => self.size = self.size - e.size()
      None => break
    }
  }
}

///|
/// Decode a header block against the current table state.
pub fn Decoder::decode(
  self : Decoder,
  block : BytesView,
) -> Array[Field] raise HpackError {
  let fields = []
  let mut pos = 0
  while pos < block.length() {
    let byte = block[pos].to_int()
    if (byte & 0x80) != 0 {
      // Indexed field.
      let r = decode_int(block[pos:], 7) catch { _ => raise Truncated }
      let field = self.lookup(r.0)
      fields.push(field)
      pos = pos + r.1
    } else if (byte & 0x40) != 0 {
      // Literal with incremental indexing.
      let (field, used) = decode_literal(block[pos:], self)
      self.insert(field.name, field.value)
      fields.push(field)
      pos = pos + used
    } else if (byte & 0x20) != 0 {
      // Dynamic table size update; only legal before any field.
      guard fields.is_empty() else {
        raise BadBlock("table size update after a field")
      }
      let r = decode_int(block[pos:], 5) catch { _ => raise Truncated }
      guard r.0 <= self.limit else {
        raise BadBlock("table size update exceeds the advertised limit")
      }
      self.max_size = r.0
      evict_to_fit(self)
      pos = pos + r.1
    } else {
      // Literal without indexing (`0000`) or never indexed (`0001`); both are
      // emitted but not stored, which is all a decoder needs to distinguish.
      let (field, used) = decode_literal(block[pos:], self)
      fields.push(field)
      pos = pos + used
    }
  }
  fields
}

///|
fn evict_to_fit(decoder : Decoder) -> Unit {
  while decoder.size > decoder.max_size {
    match decoder.entries.pop() {
      Some(e) => decoder.size = decoder.size - e.size()
      None => break
    }
  }
}

///|
/// Decode one literal representation at the start of `data`.
///
/// The first byte's top two bits choose the form; the name is either an index
/// or a literal string, and the value always follows as a literal string.
fn decode_literal(
  data : BytesView,
  decoder : Decoder,
) -> (Field, Int32) raise HpackError {
  let byte = data[0].to_int()
  // Never-indexed (`0001`) and without-indexing (`0000`) both have a 4-bit
  // name index; incremental indexing has a 6-bit one.
  let prefix = if (byte & 0x40) != 0 { 6 } else { 4 }
  let name_ref = decode_int(data, prefix) catch { _ => raise Truncated }
  let mut pos = name_ref.1
  let name = if name_ref.0 == 0 {
    guard pos < data.length() else { raise Truncated }
    let decoded = decode_string(data[pos:]) catch { _ => raise BadHuffman }
    pos = pos + decoded.1
    @utf8.decode(decoded.0) catch {
      _ => raise BadHuffman
    }
  } else {
    let field = decoder.lookup(name_ref.0)
    field.name
  }
  guard pos < data.length() else { raise Truncated }
  let value_bytes = decode_string(data[pos:]) catch { _ => raise BadHuffman }
  pos = pos + value_bytes.1
  let value = @utf8.decode(value_bytes.0) catch { _ => raise BadHuffman }
  (Field::{ name, value, }, pos)
}

///|
/// Encode fields as a header block.
///
/// The encoder is stateless and chooses the same conservative forms a server
/// wants: an exact static match is indexed, a name-only static match is a
/// literal with the name indexed, and everything else is a literal with a
/// Huffman-coded name and value. It deliberately never adds to the dynamic
/// table: a response encoder that indexes nothing is always in sync with any
/// client's decoder, which removes the entire class of table-desync bugs.
pub fn encode_fields(fields : Array[Field]) -> Bytes {
  let out = @buffer.Buffer()
  for field in fields {
    if field.name == "authorization" &&
      static_name_index(field.name) is Some(index) {
      // Tell intermediaries to keep the credential out of dynamic tables too.
      encode_int(out, index, 4, 0x10)
      encode_string(out, @utf8.encode(field.value))
      continue
    }
    match static_pair_index(field.name, field.value) {
      Some(index) => encode_int(out, index, 7, 0x80)
      None =>
        match static_name_index(field.name) {
          Some(index) => {
            // Literal without indexing, name from the static table.
            encode_int(out, index, 4, 0x00)
            encode_string(out, @utf8.encode(field.value))
          }
          None => {
            encode_int(out, 0, 4, 0x00)
            encode_string(out, @utf8.encode(field.name))
            encode_string(out, @utf8.encode(field.value))
          }
        }
    }
  }
  out.to_bytes()
}

///|
test "indexed field decodes from the static table" {
  let decoder = Decoder::new()
  // 0x82 is index 2: `:method: GET`.
  let fields = decoder.decode(b"\x82") catch { _ => fail("decode") }
  assert_eq(fields.length(), 1)
  assert_eq(fields[0].name, ":method")
  assert_eq(fields[0].value, "GET")
}

///|
test "rfc 7541 c.3.1 first request" {
  // `:method: GET`, `:scheme: http`, `:path: /`, `:authority: www.example.com`
  let decoder = Decoder::new()
  let block = b"\x82\x86\x84\x41\x8c\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff"
  let fields = decoder.decode(block) catch { _ => fail("decode") }
  assert_eq(fields.length(), 4)
  assert_eq(fields[0].name, ":method")
  assert_eq(fields[0].value, "GET")
  assert_eq(fields[3].name, ":authority")
  assert_eq(fields[3].value, "www.example.com")
  // The literal with incremental indexing was added to the dynamic table.
  // RFC 7541 §4.1: size is name + value + 32, so `:authority` +
  // `www.example.com` + 32 = 57.
  assert_eq(decoder.entries.length(), 1)
  assert_eq(decoder.size, 57)
}

///|
test "rfc 7541 c.3.2 second request reuses the dynamic entry" {
  let decoder = Decoder::new()
  let first = b"\x82\x86\x84\x41\x8c\xf1\xe3\xc2\xe5\xf2\x3a\x6b\xa0\xab\x90\xf4\xff"
  ignore(decoder.decode(first) catch { _ => fail("first") })
  // `:method: GET` (0x82), `:scheme: http` (0x86), `:path: /` (0x84),
  // `:authority` from dynamic index 62 (0xbe), `cache-control: no-cache`.
  let second = b"\x82\x86\x84\xbe\x58\x86\xa8\xeb\x10\x64\x9c\xbf"
  let fields = decoder.decode(second) catch { _ => fail("second") }
  assert_eq(fields.length(), 5)
  assert_eq(fields[3].name, ":authority")
  assert_eq(fields[3].value, "www.example.com")
  assert_eq(fields[4].name, "cache-control")
  assert_eq(fields[4].value, "no-cache")
}

///|
test "authorization uses a never-indexed literal" {
  let value = "Bearer fixture"
  let block = encode_fields([Field::{ name: "authorization", value, }])
  assert_eq(block[0].to_int() & 0xF0, 0x10)
  let decoded = Decoder::new().decode(block)
  assert_eq(decoded.length(), 1)
  assert_eq(decoded[0].name, "authorization")
  assert_eq(decoded[0].value, value)
}

///|
test "encode then decode round trips" {
  let fields = [
    Field::{ name: ":status", value: "200", },
    Field::{ name: "content-type", value: "text/plain; charset=utf-8", },
    Field::{ name: "x-custom", value: "hello", },
    Field::{ name: "set-cookie", value: "a=b; Path=/", },
  ]
  let block = encode_fields(fields)
  let decoder = Decoder::new()
  let decoded = decoder.decode(block) catch { _ => fail("decode") }
  assert_eq(decoded.length(), 4)
  let mut i = 0
  while i < fields.length() {
    assert_eq(decoded[i].name, fields[i].name)
    assert_eq(decoded[i].value, fields[i].value)
    i = i + 1
  }
}

///|
test "a table size update over the limit is rejected" {
  let decoder = Decoder::new(limit=4096)
  // 0x3f 0xe1 0x1f encodes a 5-bit prefix size of 4097.
  let block = b"\x3f\xe2\x1f"
  let r = try {
    ignore(decoder.decode(block))
    false
  } catch {
    _ => true
  }
  assert_true(r)
}

///|
test "an out-of-range index is rejected" {
  let decoder = Decoder::new()
  // 0xff with a 7-bit prefix is a continuation integer: index 127.
  let r = try {
    ignore(decoder.decode(b"\x80\x7f"))
    false
  } catch {
    _ => true
  }
  assert_true(r)
}
