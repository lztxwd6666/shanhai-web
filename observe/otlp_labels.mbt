///|
/// Convert the registry's Prometheus label pairs to OTLP string attributes.
/// Only unquoted commas and equals signs separate pairs and their values.
fn attribute_set(labels : String) -> @json.Json {
  let out = []
  let mut start = 0
  let mut equals = -1
  let mut quoted = false
  let mut escaped = false
  for i in 0..<labels.length() {
    if escaped {
      escaped = false
      continue
    }
    match labels.code_unit_at(i) {
      0x5C if quoted => escaped = true
      0x22 => quoted = !quoted
      0x3D if !quoted && equals < 0 => equals = i
      0x2C if !quoted => {
        if equals >= start {
          push_label_attribute(out, labels[start:equals], labels[equals + 1:i])
        }
        start = i + 1
        equals = -1
      }
      _ => ()
    }
  }
  if !quoted && equals >= start {
    push_label_attribute(out, labels[start:equals], labels[equals + 1:])
  }
  @json.Json::array(out)
}

///|
fn push_label_attribute(
  out : Array[@json.Json],
  name : StringView,
  value : StringView,
) -> Unit {
  guard decode_label_token(name) is Some(key) &&
    key.length() > 0 &&
    decode_label_token(value) is Some(text) else {
    return
  }
  out.push(
    @json.Json::object(
      Map([
        ("key", @json.Json::string(key)),
        (
          "value",
          @json.Json::object(Map([("stringValue", @json.Json::string(text))])),
        ),
      ]),
    ),
  )
}

///|
/// Decode the Prometheus escapes in a quoted name or value. Keep accepting
/// unquoted tokens for callers that previously used them in the OTLP path.
fn decode_label_token(token : StringView) -> String? {
  let trimmed = token.trim()
  if !trimmed.has_prefix("\"") {
    return Some(trimmed.to_owned())
  }
  guard trimmed.length() >= 2 && trimmed.has_suffix("\"") else { return None }
  let inner = trimmed[1:trimmed.length() - 1]
  let out = StringBuilder(capacity=inner.length())
  let mut escaped = false
  for ch in inner {
    if escaped {
      match ch {
        '\\' | '"' => out.write_char(ch)
        'n' => out.write_char('\n')
        _ => return None
      }
      escaped = false
    } else {
      match ch {
        '\\' => escaped = true
        '"' | '\n' => return None
        _ => out.write_char(ch)
      }
    }
  }
  if escaped {
    None
  } else {
    Some(out.to_string())
  }
}
