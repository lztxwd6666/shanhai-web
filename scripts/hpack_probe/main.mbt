///|
fn nibble(ch : UInt16) -> Int32 {
  if ch >= 0x61 && ch <= 0x66 {
    ch.to_int() - 'a'.to_int() + 10
  } else {
    ch.to_int() - '0'.to_int()
  }
}

///|
fn from_hex(text : String) -> Bytes {
  let bytes = FixedArray::make(text.length() / 2, b'\x00')
  for i in 0..<bytes.length() {
    bytes[i] = (nibble(text[i * 2]) * 16 + nibble(text[i * 2 + 1])).to_byte()
  }
  bytes.unsafe_reinterpret_as_bytes()
}

///|
fn to_hex(bytes : Bytes) -> String {
  let digits = "0123456789abcdef"
  let text = StringBuilder()
  for byte in bytes {
    text.write_char(digits[byte.to_int() / 16].to_int().unsafe_to_char())
    text.write_char(digits[byte.to_int() % 16].to_int().unsafe_to_char())
  }
  text.to_string()
}

///|
fn main {
  let args = @env.args()
  if args[1] == "decode" {
    let state = @http2.Decoder::new()
    for block in args[2:] {
      let fields = state.decode(from_hex(block)[:])
      println(
        @json.to_json(fields.map(field => (field.name, field.value))).stringify(),
      )
    }
  } else {
    for block in args[2:] {
      let fields : Array[@http2.Field] = []
      for pair in block.split("\t") {
        guard pair.split_once("=") is Some((name, value)) else {
          abort("invalid positive fixture argument")
        }
        fields.push({ name: name.to_owned(), value: value.to_owned(), })
      }
      println(to_hex(@http2.encode_fields(fields)))
    }
  }
}
