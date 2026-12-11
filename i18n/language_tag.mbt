///|
/// An already-validated, normalized language tag.
///
/// The text is trimmed and ASCII-lower-cased, and `LanguageTag::parse` rejects
/// anything that is not an RFC 4647 `language-range` shape. A value of this
/// type can therefore be written to `Content-Language` or compared against a
/// catalog without re-checking it.
#derive(Debug, Eq)
pub struct LanguageTag {
  priv text : String
}

///|
/// Parse and normalize a language tag (RFC 4647 §2.1 `language-range` shape).
///
/// Accepts `zh-Hant-TW`, `en-US`, and `sr-Latn-RS`; rejects the wildcard, empty
/// subtags, non-ASCII input, subtags longer than eight bytes, and inputs over
/// 256 bytes. Returns `None` rather than raising because a malformed tag is
/// peer input.
pub fn LanguageTag::parse(text : StringView) -> LanguageTag? {
  let trimmed = text.trim()
  if trimmed.length() == 0 || trimmed.length() > 256 {
    return None
  }
  let lower = @util.to_lower(trimmed)
  let mut first = true
  for part in lower.split("-") {
    let len = part.length()
    if len == 0 || len > 8 {
      return None
    }
    for i in 0..<len {
      let c = part.code_unit_at(i)
      let ok = if first {
        // The primary subtag is alphabetic; `*` is not a tag.
        c >= 97 && c <= 122
      } else {
        // Later subtags may carry digits (`sr-Latn-RS`, `es-419`).
        (c >= 97 && c <= 122) || (c >= 48 && c <= 57)
      }
      if !ok {
        return None
      }
    }
    first = false
  }
  Some({ text: lower, })
}

///|
/// The normalized tag text: trimmed, ASCII-lower-cased.
pub fn LanguageTag::text(self : LanguageTag) -> String {
  self.text
}
