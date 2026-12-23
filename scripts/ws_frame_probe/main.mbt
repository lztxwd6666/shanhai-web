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
    for item in args[2:] {
      let parts = item.split(":").collect()
      let raw = from_hex(parts[1].to_owned())
      guard @ws.decode(raw[:], is_client=parts[0] == "1") is Frame(frame, used) else {
        abort("valid frame was not complete")
      }
      let row : Json = {
        "fin": @json.to_json(frame.fin),
        "rsv": @json.to_json([frame.rsv1, frame.rsv2, frame.rsv3]),
        "opcode": @json.to_json(frame.opcode.code()),
        "payload": @json.Json::string(to_hex(frame.payload)),
        "used": @json.to_json(used),
      }
      println(row.stringify())
    }
  } else {
    for item in args[2:] {
      let parts = item.split(":").collect()
      let code = @string.parse_int(parts[2])
      guard @ws.Opcode::of(code) is Some(opcode) else {
        abort("fixture opcode")
      }
      let frame : @ws.Frame = {
        fin: parts[1] == "1",
        rsv1: false,
        rsv2: false,
        rsv3: false,
        opcode,
        payload: from_hex(parts[3].to_owned()),
      }
      let mask = if parts[0] == "1" { Some(b"demo") } else { None }
      println(to_hex(@ws.encode(frame, mask?)))
    }
  }
}
