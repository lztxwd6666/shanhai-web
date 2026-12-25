///|
/// The output context of an interpolated value.
///
/// Every context has its own escaping rule because every context has its own
/// way to break out. Choose the context that matches where the bytes land;
/// `Piece::Value` is `Html`, so a template that never names a context keeps
/// the 1.x behavior.
#derive(Eq, Debug)
pub(all) enum Context {
  /// HTML text and double- or single-quoted attribute values.
  ///
  /// Escapes `& < > " '`. Correct inside `<p>…</p>` and `attr="…"`.
  Html
  /// An unquoted attribute value, as in `href=/u/abc`.
  ///
  /// The HTML rule plus the characters that end an unquoted value: space,
  /// tab, LF, CR, FF, `=` and backtick. A space would otherwise start the next
  /// attribute.
  UnquotedAttribute
  /// A URL query key or value (`?q=…`, `?next=…`).
  ///
  /// Percent-encodes every byte outside the RFC 3986 unreserved set, as one
  /// component. Use it for a value placed inside a URL, not for a whole URL.
  Url
  /// A JavaScript string literal inside a `<script>` element, as in
  /// `let name = "…";`.
  ///
  /// Produces a JS-safe literal. `< > & /` become `\uXXXX`, U+2028/U+2029
  /// become escapes, and quotes, backslash, CR/LF and the controls become
  /// escapes, so no byte can close the string, close `</script`, or start a
  /// statement.
  JavaScript
  /// A CSS string or `url(…)` token inside `<style>` or `style="…"`.
  ///
  /// Escapes backslash, both quotes, `( ) : ; ,`, angle brackets, `&`,
  /// newlines and controls as CSS hex escapes (`\HH `, the form that cannot
  /// run into a following character).
  Css
}

///|
/// Escape `s` for `context`.
///
/// This is the single entry point the renderer and callers share; the
/// per-context functions below are public so a caller that builds a string by
/// hand can use the same rules without going through `Template`.
pub fn escape(context : Context, s : StringView) -> String {
  match context {
    Html => escape_html(s)
    UnquotedAttribute => escape_unquoted_attribute(s)
    Url => escape_url(s)
    JavaScript => escape_js_string(s)
    Css => escape_css(s)
  }
}

///|
/// Escape the five characters that can break out of HTML text or a quoted
/// attribute: `& < > " '`.
///
/// This is the rule for `Context::Html`; `Piece::Value` uses it.
pub fn escape_html(s : StringView) -> String {
  @util.escape_html(s)
}

///|
/// Escape a value placed in an unquoted attribute, as in `<a href=/u/VALUE>`.
///
/// Applies the HTML rule and also escapes the characters that end an unquoted
/// value — space, tab, LF, CR, FF, `=` and backtick — as `&#XX;`, so a value
/// such as `x onmouseover=alert(1)` stays one inert attribute value instead of
/// becoming two attributes.
pub fn escape_unquoted_attribute(s : StringView) -> String {
  let out = @buffer.Buffer()
  for c in s {
    match c {
      '<' => out.write_string_utf8("&lt;")
      '>' => out.write_string_utf8("&gt;")
      '&' => out.write_string_utf8("&amp;")
      '"' => out.write_string_utf8("&quot;")
      '\'' => out.write_string_utf8("&#39;")
      ' ' => out.write_string_utf8("&#32;")
      '\t' => out.write_string_utf8("&#9;")
      '\n' => out.write_string_utf8("&#10;")
      '\r' => out.write_string_utf8("&#13;")
      '\u{c}' => out.write_string_utf8("&#12;")
      '=' => out.write_string_utf8("&#61;")
      '`' => out.write_string_utf8("&#96;")
      _ => out.write_char_utf8(c)
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Percent-encode `s` as one URL component, as `Context::Url` does.
///
/// The whole string is one component: every byte outside the RFC 3986
/// unreserved set `A-Z a-z 0-9 - . _ ~` becomes `%XX`, a space becomes `%20`
/// (never `+`), and `& = ? # / : +` are all encoded, so a value cannot add a
/// query parameter or leave the path it is placed in.
///
/// To keep the delimiters of a complete URL and validate its scheme, use
/// `safe_url_href` instead. HTML-escape that result in a quoted attribute.
pub fn escape_url(s : StringView) -> String {
  @percent.encode(s)
}

///|
/// The error `safe_url_href` raises.
pub suberror InvalidUrl {
  /// The URL was empty.
  Empty
  /// The URL began with a scheme that is not on the allowlist.
  InvalidScheme(String)
}

///|
/// Is `scheme` one a server-rendered page may link to?
///
/// The allowlist is `http`, `https`, `mailto`, `tel`, `ftp`, `sms`; a browser
/// navigates to all of them without running code. Everything else —
/// `javascript`, `data`, `vbscript` — is refused. The comparison is
/// case-insensitive ASCII, which matches browser scheme normalization.
pub fn is_safe_url_scheme(scheme : StringView) -> Bool {
  match scheme.to_lower() {
    "http" | "https" | "mailto" | "tel" | "ftp" | "sms" => true
    _ => false
  }
}

///|
/// Validate the scheme and encode URL bytes for an untrusted link.
/// This returns URL text, not HTML markup. In a quoted `href` or `src`,
/// interpolate the result with `Piece::Value`, not `Piece::Trusted`.
///
/// The value is normalized the way a browser does (`java\tscript:` becomes
/// `javascript:`), then a leading `name:` prefix is checked against
/// `is_safe_url_scheme`, so `javascript:alert(1)` is refused whether it arrives
/// literally, with an embedded tab, or with surrounding spaces.
///
/// A raw `&` anywhere in the scheme region is refused too: a browser decodes
/// HTML character references inside an attribute value before it parses the
/// URL, so `javascript&#58;alert(1)` and `javascript&colon;alert(1)` hide the
/// colon from a raw-text check. After the scheme region, URL delimiters
/// such as the `&` between query fields are preserved. The surrounding
/// HTML attribute needs its own escaping so those fields reach the browser
/// unchanged. Existing well-formed percent triplets in the URL body remain
/// byte-for-byte intact; a percent sign without two hexadecimal digits is
/// encoded as `%25`. Use escape_url when serializing a raw component value.
///
/// This blocks script schemes; it does not pin the origin, so a caller that
/// accepts a user-chosen absolute URL still has to allowlist its host.
pub fn safe_url_href(s : StringView) -> String raise {
  let cleaned = normalize_url_href(s)
  if cleaned.is_empty() {
    raise InvalidUrl::Empty
  }
  if scheme_region_is_opaque(cleaned) {
    raise InvalidUrl::InvalidScheme(cleaned)
  }
  match scheme_end(cleaned) {
    Some(end) => {
      let scheme = cleaned[:end]
      if !is_safe_url_scheme(scheme) {
        raise InvalidUrl::InvalidScheme(cleaned)
      }
      // The scheme is an allowlisted ASCII token, so it stays literal; a
      // percent-encoded scheme would not be a scheme to a browser.
      scheme.to_owned() + ":" + url_structure_encode(cleaned[end + 1:])
    }
    None => url_structure_encode(cleaned)
  }
}

///|
/// Does the URL's scheme region — from the start to the first `:`, `/`, `?` or
/// `#` — contain a raw `&` or a C0 control?
///
/// `&` cannot appear in a scheme, so before the first `:` its only role is to
/// start a character reference such as `&#58;` or `&colon;`. A browser decodes
/// that in an attribute value before it parses the URL, so a raw-text scheme
/// check has to refuse the value instead of guessing what it decodes to.
///
/// A leftover C0 control or DEL (tab, LF and CR are already removed by
/// `normalize_url_href`) has no legitimate role before a scheme either, and
/// legacy URL parsers have treated a NUL as ignorable, so it is refused rather
/// than percent-encoded into `java%00script:`.
fn scheme_region_is_opaque(s : StringView) -> Bool {
  for b in @utf8.encode(s) {
    match b {
      b'&' => return true
      b':' | b'/' | b'?' | b'#' => return false
      b if b < 0x20 || b == 0x7F => return true
      _ => ()
    }
  }
  false
}

///|
/// Normalize a URL the way a browser does before it parses it: remove ASCII tab
/// and newline anywhere, then trim leading and trailing C0 controls and spaces.
///
fn normalize_url_href(s : StringView) -> String {
  let out = @buffer.Buffer()
  for c in s {
    if c != '\t' && c != '\n' && c != '\r' {
      out.write_char_utf8(c)
    }
  }
  let text = @utf8.decode_lossy(out.to_bytes())
  let trimmed = text[:]
  let mut start = 0
  let mut end = trimmed.length()
  while start < end {
    let n = trimmed.unsafe_get(start).to_int()
    if n <= 0x20 {
      start = start + 1
    } else {
      break
    }
  }
  while end > start {
    let n = trimmed.unsafe_get(end - 1).to_int()
    if n <= 0x20 {
      end = end - 1
    } else {
      break
    }
  }
  trimmed[start:end].to_owned()
}

///|
/// Encode a URL body (the part after the scheme) while keeping URL structure
/// and existing valid percent triplets intact. Never decode a triplet here.
fn url_structure_encode(s : StringView) -> String {
  let out = @buffer.Buffer()
  let bytes = @utf8.encode(s)
  let mut i = 0
  while i < bytes.length() {
    let b = bytes[i]
    if b == b'%' &&
      bytes.length() - i >= 3 &&
      is_url_hex_digit(bytes[i + 1]) &&
      is_url_hex_digit(bytes[i + 2]) {
      out.write_byte(b)
      out.write_byte(bytes[i + 1])
      out.write_byte(bytes[i + 2])
      i += 3
      continue
    }
    if is_url_literal(b) {
      out.write_byte(b)
    } else {
      out.write_byte(b'%')
      write_hex_digit_upper(out, (b.to_int() >> 4) & 0xF)
      write_hex_digit_upper(out, b.to_int() & 0xF)
    }
    i += 1
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
fn is_url_hex_digit(b : Byte) -> Bool {
  b is (b'0'..<=b'9' | b'a'..<=b'f' | b'A'..<=b'F')
}

///|
/// Bytes that may stay literal in a URL: the unreserved set plus the RFC 3986
/// component delimiters.
fn is_url_literal(b : Byte) -> Bool {
  match b {
    b'A'..<=b'Z' | b'a'..<=b'z' | b'0'..<=b'9' | b'-' | b'.' | b'_' | b'~' =>
      true
    b':'
    | b'/'
    | b'?'
    | b'#'
    | b'['
    | b']'
    | b'@'
    | b'!'
    | b'$'
    | b'&'
    | b'('
    | b')'
    | b'*'
    | b'+'
    | b','
    | b';'
    | b'=' => true
    _ => false
  }
}

///|
/// Is `b` a byte an RFC 3986 scheme may contain after its first letter?
fn is_scheme_char(b : Byte) -> Bool {
  match b {
    b'a'..<=b'z' | b'A'..<=b'Z' | b'0'..<=b'9' | b'+' | b'-' | b'.' => true
    _ => false
  }
}

///|
/// The byte index of the `:` that ends a leading RFC 3986 scheme, or `None`.
///
/// The scheme grammar is ASCII, so a byte index is also the UTF-16 index used
/// to slice the original string. The first character must be a letter; the
/// scan stops at the first `:` or at any character a scheme cannot contain.
fn scheme_end(s : StringView) -> Int32? {
  let bytes = @utf8.encode(s)
  let len = bytes.length()
  guard len > 0 else { return None }
  match bytes[0] {
    b'a'..<=b'z' | b'A'..<=b'Z' => ()
    _ => return None
  }
  let mut i = 1
  while i < len {
    let b = bytes[i]
    if b == b':' {
      return Some(i)
    }
    if is_scheme_char(b) {
      i = i + 1
    } else {
      return None
    }
  }
  None
}

///|
/// Escape a value for a JavaScript string literal inside a `<script>`.
///
/// `& < > " ' /` become `\uXXXX`; backslash and `\b \f \n \r \t` stay readable
/// escapes; other C0 controls and DEL become `\uXXXX`; U+2028 and U+2029
/// become escapes; non-ASCII scalars are escaped, one above the BMP as a
/// surrogate pair. The result cannot end the string, end `</script`, or start
/// a JavaScript statement.
pub fn escape_js_string(s : StringView) -> String {
  let out = @buffer.Buffer()
  for c in s {
    match c {
      '&' => out.write_string_utf8("\\u0026")
      '<' => out.write_string_utf8("\\u003C")
      '>' => out.write_string_utf8("\\u003E")
      '"' => out.write_string_utf8("\\u0022")
      '\'' => out.write_string_utf8("\\u0027")
      '/' => out.write_string_utf8("\\u002F")
      '\\' => out.write_string_utf8("\\\\")
      '\u{8}' => out.write_string_utf8("\\b")
      '\u{c}' => out.write_string_utf8("\\f")
      '\n' => out.write_string_utf8("\\n")
      '\r' => out.write_string_utf8("\\r")
      '\t' => out.write_string_utf8("\\t")
      '\u{2028}' => out.write_string_utf8("\\u2028")
      '\u{2029}' => out.write_string_utf8("\\u2029")
      c if c.to_int() < 0x20 || c.to_int() == 0x7F =>
        write_js_unicode_escape(out, c.to_int())
      c if c.to_int() < 0x80 => out.write_char_utf8(c)
      _ => write_js_unicode_escape(out, c.to_int())
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Write `\uXXXX`, using a surrogate pair above the BMP so the source is valid
/// UTF-16.
fn write_js_unicode_escape(out : @buffer.Buffer, code_point : Int32) -> Unit {
  if code_point <= 0xFFFF {
    out.write_string_utf8("\\u")
    write_hex4(out, code_point)
  } else {
    let offset = code_point - 0x10000
    out.write_string_utf8("\\u")
    write_hex4(out, 0xD800 + (offset >> 10))
    out.write_string_utf8("\\u")
    write_hex4(out, 0xDC00 + (offset & 0x3FF))
  }
}

///|
/// Escape a value for a CSS string or `url(…)` token.
///
/// Backslash, both quotes, `( ) : ; ,`, angle brackets, `&`, newlines, tabs
/// and the C0 controls become CSS hex escapes with a trailing space (`\HH `),
/// a form that cannot continue into the next character. Non-ASCII scalars are
/// escaped too. `{` and `}` stay literal because they are inert inside a
/// string; quote the value if it is not.
pub fn escape_css(s : StringView) -> String {
  let out = @buffer.Buffer()
  for c in s {
    match c {
      '\\' => out.write_string_utf8("\\5c ")
      '"' => out.write_string_utf8("\\22 ")
      '\'' => out.write_string_utf8("\\27 ")
      '(' => out.write_string_utf8("\\28 ")
      ')' => out.write_string_utf8("\\29 ")
      ':' => out.write_string_utf8("\\3a ")
      ';' => out.write_string_utf8("\\3b ")
      ',' => out.write_string_utf8("\\2c ")
      '<' => out.write_string_utf8("\\3c ")
      '>' => out.write_string_utf8("\\3e ")
      '&' => out.write_string_utf8("\\26 ")
      '\n' => out.write_string_utf8("\\a ")
      '\r' => out.write_string_utf8("\\d ")
      '\t' => out.write_string_utf8("\\9 ")
      '\u{c}' => out.write_string_utf8("\\c ")
      c if c.to_int() < 0x20 || c.to_int() == 0x7F =>
        write_css_hex(out, c.to_int())
      c if c.to_int() < 0x80 => out.write_char_utf8(c)
      _ => write_css_hex(out, c.to_int())
    }
  }
  @utf8.decode_lossy(out.to_bytes())
}

///|
/// Write a lowercase hex escape with no fixed width, then the trailing space
/// that ends it.
fn write_css_hex(out : @buffer.Buffer, code_point : Int32) -> Unit {
  out.write_char_utf8('\\')
  let mut started = false
  let mut shift = 20
  while shift >= 0 {
    let nibble = (code_point >> shift) & 0xF
    if started || nibble != 0 || shift == 0 {
      write_hex_digit_lower(out, nibble)
      started = true
    }
    shift = shift - 4
  }
  out.write_char_utf8(' ')
}

///|
fn write_hex_digit_upper(out : @buffer.Buffer, d : Int32) -> Unit {
  let base = if d < 10 { 0x30 } else { 0x41 - 10 }
  out.write_char_utf8((base + d).unsafe_to_char())
}

///|
fn write_hex_digit_lower(out : @buffer.Buffer, d : Int32) -> Unit {
  let base = if d < 10 { 0x30 } else { 0x61 - 10 }
  out.write_char_utf8((base + d).unsafe_to_char())
}

///|
fn write_hex4(out : @buffer.Buffer, n : Int32) -> Unit {
  write_hex_digit_upper(out, (n >> 12) & 0xF)
  write_hex_digit_upper(out, (n >> 8) & 0xF)
  write_hex_digit_upper(out, (n >> 4) & 0xF)
  write_hex_digit_upper(out, n & 0xF)
}
