///|
/// Compare a decimal exponent with the mantissa's scale without an
/// unbounded integer conversion. Once larger than the source length it
/// cannot change that comparison.
fn decimal_exponent(text : StringView, cap : Int64) -> Int64? {
  let negative = text.has_prefix("-")
  let digits = if negative || text.has_prefix("+") { text[1:] } else { text }
  guard !digits.is_empty() else { return None }
  let mut magnitude = 0L
  for c in digits.iter() {
    guard c >= '0' && c <= '9' else { return None }
    magnitude = (magnitude * 10L + (c.to_int() - '0'.to_int()).to_int64()).min(
      cap,
    )
  }
  Some(if negative { -magnitude } else { magnitude })
}

///|
/// A nonzero mantissa is integral exactly when the exponent shifts the
/// decimal point past its last nonzero digit. Zero is always integral.
fn decimal_is_integer(text : String) -> Bool {
  let end = text
    .find("e")
    .unwrap_or(text.length())
    .min(text.find("E").unwrap_or(text.length()))
  let start = if text.has_prefix("-") { 1 } else { 0 }
  guard end > start else { return false }
  let exponent = if end == text.length() {
    0L
  } else {
    guard decimal_exponent(text[end + 1:], text.length().to_int64() + 1L)
      is Some(value) else {
      return false
    }
    value
  }
  let mut fractional = 0L
  let mut trailing = 0L
  let mut saw_digit = false
  let mut nonzero = false
  let mut after_dot = false
  for c in text[start:end].iter() {
    if c == '.' && !after_dot && saw_digit {
      after_dot = true
    } else {
      guard c >= '0' && c <= '9' else { return false }
      saw_digit = true
      if after_dot {
        fractional += 1L
      }
      if c == '0' {
        trailing += 1L
      } else {
        trailing = 0L
        nonzero = true
      }
    }
  }
  saw_digit &&
  (!after_dot || fractional > 0L) &&
  (!nonzero || exponent >= fractional - trailing)
}
