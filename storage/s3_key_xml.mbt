///|
/// Decode XML character references in a scalar S3 Key, without reinterpreting
/// the decoded output. Only the five predefined entities are supported.
fn decode_s3_key_xml_text(text : StringView) -> String? {
  guard text.find("&") is Some(first) else { return Some(text.to_owned()) }
  let out = StringBuilder(capacity=text.length())
  out.write_stringview(text[:first])
  let mut rest = text[first + 1:]
  for ;; {
    guard rest.find(";") is Some(end) &&
      s3_xml_reference(rest[:end]) is Some(decoded) else {
      return None
    }
    out.write_char(decoded)
    let after = rest[end + 1:]
    match after.find("&") {
      None => {
        out.write_stringview(after)
        break Some(out.to_string())
      }
      Some(next) => {
        out.write_stringview(after[:next])
        rest = after[next + 1:]
      }
    }
  }
}

///|
fn s3_xml_reference(reference : StringView) -> Char? {
  if reference == "amp" {
    Some('&')
  } else if reference == "lt" {
    Some('<')
  } else if reference == "gt" {
    Some('>')
  } else if reference == "quot" {
    Some('"')
  } else if reference == "apos" {
    Some('\'')
  } else if reference.has_prefix("#x") {
    s3_xml_character(reference[2:], 16)
  } else if reference.has_prefix("#") {
    s3_xml_character(reference[1:], 10)
  } else {
    None
  }
}

///|
fn s3_xml_character(digits : StringView, radix : Int32) -> Char? {
  if digits.is_empty() {
    return None
  }
  let mut point = 0
  for ch in digits {
    let digit = if ch >= '0' && ch <= '9' {
      ch.to_int() - '0'.to_int()
    } else if ch >= 'a' && ch <= 'f' {
      ch.to_int() - 'a'.to_int() + 10
    } else if ch >= 'A' && ch <= 'F' {
      ch.to_int() - 'A'.to_int() + 10
    } else {
      return None
    }
    if digit >= radix || point > (0x10ffff - digit) / radix {
      return None
    }
    point = point * radix + digit
  }
  if point == 0x9 ||
    point == 0xa ||
    point == 0xd ||
    (point >= 0x20 && point <= 0xd7ff) ||
    (point >= 0xe000 && point <= 0xfffd) ||
    point >= 0x10000 {
    point.to_char()
  } else {
    None
  }
}
