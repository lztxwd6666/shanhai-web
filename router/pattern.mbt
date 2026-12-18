///|
/// A closed constraint for a captured path segment. Constraints match the
/// canonical segment without decoding percent escapes, and only ASCII classes
/// are offered, so percent-encoded bytes never satisfy them.
#derive(Eq, Debug)
pub(all) enum Constraint {
  /// One or more ASCII decimal digits: pattern syntax `{name:\d+}`.
  Digits
  /// One or more ASCII letters, digits, or underscores: `{name:\w+}`.
  Word
}

///|
/// Whether `segment` satisfies this constraint. An empty segment never does.
pub fn Constraint::matches(self : Constraint, segment : StringView) -> Bool {
  if segment.is_empty() {
    return false
  }
  for ch in segment {
    let ok = match self {
      Digits => ch >= '0' && ch <= '9'
      Word =>
        (ch >= 'a' && ch <= 'z') ||
        (ch >= 'A' && ch <= 'Z') ||
        (ch >= '0' && ch <= '9') ||
        ch == '_'
    }
    if !ok {
      return false
    }
  }
  true
}

///|
/// One parsed path segment of a route pattern.
#derive(Eq, Debug)
pub(all) enum Segment {
  /// A literal segment that must match exactly.
  Static(String)
  /// A `{name}` segment that captures one path segment.
  Dynamic(String)
  /// A `{name:\d+}` or `{name:\w+}` segment that captures a constrained
  /// single segment.
  Constrained(String, Constraint)
  /// A `{name:*}` segment that captures the remainder of the path.
  CatchAll(String)
}

///|
/// A compiled route pattern.
pub struct Pattern {
  /// The raw pattern text, e.g. `/users/{id}`.
  source : String
  /// The parsed segments, excluding the leading slash.
  segments : Array[Segment]
  /// Whether the pattern ends with a catch-all segment.
  has_catch_all : Bool
  /// Number of leading `Static` segments, precomputed at compile time.
  ///
  /// `Table::resolve` ranks dynamic candidates by this value; caching it keeps
  /// that comparison off the per-request path.
  static_prefix : Int32
  /// Whether any segment is dynamic, precomputed for the same reason.
  dynamic : Bool
  /// The static spelling in canonical form (see `Pattern::canonical_source`).
  ///
  /// Static literals are stored canonicalized so a canonical request path can
  /// be compared against them directly: `/café` and `/caf%C3%A9` compile to the
  /// same key and match the same requests.
  canonical : String
}

///|
/// Errors from compiling a pattern.
#derive(Debug, Eq)
pub suberror PatternError {
  /// The pattern does not start with `/`.
  MissingLeadingSlash(String)
  /// A `{...}` section was malformed.
  BadParameter(String)
  /// A catch-all was not the last segment.
  CatchAllNotLast(String)
  /// The pattern was empty.
  Empty
}

///|
/// Compile a route pattern.
///
/// Pattern syntax:
/// - `/users` matches only `/users`;
/// - `/users/{id}` captures one non-empty segment;
/// - `/users/{id:\\d+}` captures one segment of ASCII digits and
///   `/users/{name:\\w+}` captures ASCII letters, digits, or underscores;
/// - `/users/{id}/profile` matches three segments;
/// - `/files/{path:*}` captures everything after `/files/`;
/// - a trailing slash is significant (`/users/` differs from `/users`).
pub fn Pattern::compile(source : String) -> Pattern raise PatternError {
  if source.length() == 0 {
    raise Empty
  }
  if !source.has_prefix("/") {
    raise MissingLeadingSlash(source)
  }
  let segments = []
  let parts = source[1:].split("/").collect()
  let count = parts.length()
  let mut index = 0
  for part in parts {
    if part.length() == 0 {
      // Empty segment: only legal as the final one (trailing slash).
      if index + 1 < count {
        raise BadParameter(source)
      }
      segments.push(Segment::Static(""))
      index = index + 1
      continue
    }
    if part.has_prefix("{") {
      if !part.has_suffix("}") {
        raise BadParameter(part.to_owned())
      }
      let inner = part[1:part.length() - 1]
      if inner.length() == 0 {
        raise BadParameter(part.to_owned())
      }
      if inner.has_suffix(":*") {
        let name = inner[:inner.length() - 2]
        if !valid_name(name) {
          raise BadParameter(part.to_owned())
        }
        if index + 1 < count {
          raise CatchAllNotLast(source)
        }
        segments.push(Segment::CatchAll(name.to_owned()))
      } else {
        match inner.find(":") {
          Some(colon) => {
            let name = inner[:colon]
            let spec = inner[colon + 1:]
            if !valid_name(name) {
              raise BadParameter(part.to_owned())
            }
            let constraint = if spec == "\\d+" {
              Constraint::Digits
            } else if spec == "\\w+" {
              Constraint::Word
            } else {
              raise BadParameter(part.to_owned())
            }
            segments.push(Segment::Constrained(name.to_owned(), constraint))
          }
          None => {
            if !valid_name(inner) {
              raise BadParameter(part.to_owned())
            }
            segments.push(Segment::Dynamic(inner.to_owned()))
          }
        }
      }
    } else {
      if part.contains("{") || part.contains("}") {
        raise BadParameter(part.to_owned())
      }
      // Store the literal in canonical form. A request path is canonicalized
      // once by the server, so `/café`, `/caf%C3%A9`, and `/a b`/`/a%20b` must
      // compare equal here or one spelling would silently 404.
      segments.push(Segment::Static(canonical_segment(part.to_owned())))
    }
    index = index + 1
  }
  let has_catch_all = match segments.get(segments.length() - 1) {
    Some(Segment::CatchAll(_)) => true
    _ => false
  }
  let mut static_prefix = 0
  let mut dynamic = false
  for seg in segments {
    match seg {
      Static(_) => if !dynamic { static_prefix = static_prefix + 1 }
      _ => dynamic = true
    }
  }
  // Canonical key for the static index: the canonical literals joined back up,
  // preserving an empty trailing segment.
  let canonical = if dynamic {
    ""
  } else {
    let out = @buffer.Buffer()
    let mut first = true
    for seg in segments {
      match seg {
        Static(text) => {
          if !first {
            out.write_byte(b'/')
          }
          out.write_string_utf8(text)
          first = false
        }
        _ => ()
      }
    }
    // The leading slash plus every separator: one more than the segment count.
    let joined = @utf8.decode(out.to_bytes()) catch { _ => "" }
    "/" + joined
  }
  { source, segments, has_catch_all, static_prefix, dynamic, canonical, }
}

///|
/// Canonicalize one literal segment of a route pattern.
///
/// Decodes unreserved escapes and percent-encodes everything that is not
/// unreserved, matching what `web.canonicalize_path` produces for a request
/// segment. Raw non-ASCII text is encoded, so `/café` compiles to
/// `/caf%C3%A9` and matches both spellings.
///
/// A literal with a malformed escape is rejected: it can never be typed by a
/// client that sends a valid target.
fn canonical_segment(part : String) -> String raise PatternError {
  let bytes = @utf8.encode(part)
  let out = @buffer.Buffer()
  let digits = "0123456789ABCDEF"
  let mut i = 0
  while i < bytes.length() {
    let byte = bytes[i]
    if byte == b'%' {
      if i + 2 >= bytes.length() {
        raise BadParameter(part)
      }
      let hi = hex_value(bytes[i + 1])
      let lo = hex_value(bytes[i + 2])
      let (hi, lo) = match (hi, lo) {
        (Some(hi), Some(lo)) => (hi, lo)
        _ => raise BadParameter(part)
      }
      let decoded = (hi * 16 + lo).to_byte()
      if is_unreserved(decoded) {
        out.write_byte(decoded)
      } else {
        out.write_byte(b'%')
        out.write_byte(digits[decoded.to_int() / 16].to_byte())
        out.write_byte(digits[decoded.to_int() % 16].to_byte())
      }
      i = i + 3
    } else if is_unreserved(byte) {
      out.write_byte(byte)
      i = i + 1
    } else {
      // A rune that is not unreserved: percent-encode every byte of it. The
      // leading byte's width comes from the UTF-8 form.
      let width = rune_width(byte)
      let mut j = 0
      while j < width && i < bytes.length() {
        let b = bytes[i]
        out.write_byte(b'%')
        out.write_byte(digits[b.to_int() / 16].to_byte())
        out.write_byte(digits[b.to_int() % 16].to_byte())
        i = i + 1
        j = j + 1
      }
    }
  }
  @utf8.decode(out.to_bytes()) catch {
    _ => ""
  }
}

///|
/// The byte width of the UTF-8 sequence that starts with `lead`.
fn rune_width(lead : Byte) -> Int32 {
  let b = lead.to_int()
  if b < 0x80 {
    1
  } else if b < 0xE0 {
    2
  } else if b < 0xF0 {
    3
  } else {
    4
  }
}

///|
fn is_unreserved(byte : Byte) -> Bool {
  let b = byte.to_int()
  (b >= 'a' && b <= 'z') ||
  (b >= 'A' && b <= 'Z') ||
  (b >= '0' && b <= '9') ||
  b == '-' ||
  b == '.' ||
  b == '_' ||
  b == '~'
}

///|
fn hex_value(byte : Byte) -> Int32? {
  match byte {
    b'0'..<=b'9' => Some((byte - b'0').to_int())
    b'a'..<=b'f' => Some((byte - b'a').to_int() + 10)
    b'A'..<=b'F' => Some((byte - b'A').to_int() + 10)
    _ => None
  }
}

///|
fn valid_name(name : StringView) -> Bool {
  if name.length() == 0 {
    return false
  }
  for c in name {
    match c {
      'a'..<='z' | 'A'..<='Z' | '_' | '0'..<='9' => ()
      _ => return false
    }
  }
  true
}

///|
/// The raw pattern text.
pub fn Pattern::source(self : Pattern) -> String {
  self.source
}

///|
/// The pattern's segments.
///
/// Returns a copy: an `Array` is mutable and shared by reference, so handing
/// out the internal one would let a caller `clear()` or rewrite the segments of
/// a compiled pattern that a route table is still using.
pub fn Pattern::segments(self : Pattern) -> Array[Segment] {
  self.segments.copy()
}

///|
/// Whether the pattern ends with a catch-all.
pub fn Pattern::has_catch_all(self : Pattern) -> Bool {
  self.has_catch_all
}

///|
/// Number of leading static segments (precomputed).
pub fn Pattern::static_prefix_len(self : Pattern) -> Int32 {
  self.static_prefix
}

///|
/// Whether the pattern contains a dynamic segment (precomputed).
pub fn Pattern::is_dynamic(self : Pattern) -> Bool {
  self.dynamic
}

///|
/// The pattern's static spelling in canonical form.
///
/// Static literals are stored canonicalized (percent-encoded with unreserved
/// characters decoded), so this is the key a canonical request path is
/// compared against. Empty for a pattern with any dynamic segment.
pub fn Pattern::canonical_source(self : Pattern) -> String {
  self.canonical
}

///|
/// The number of segments this pattern requires (O(1)).
pub fn Pattern::segment_count(self : Pattern) -> Int32 {
  self.segments.length()
}

///|
/// The number of segments in `path` (the length of `path[1:].split("/")`).
///
/// Exposed so a route table can compute the shape once per request and reject
/// candidates with a different segment count in O(1), instead of making every
/// candidate walk the path.
pub fn count_segments(path : StringView) -> Int32 {
  segment_count(path)
}

///|
/// Count the path segments produced by `path[1:].split("/")`.
///
/// `split` yields `slashes + 1` pieces, so the count needs no allocation.
fn segment_count(path : StringView) -> Int32 {
  let len = path.length()
  let mut n = 1
  let mut i = 1
  while i < len {
    // '/' is ASCII, so a byte scan cannot split a multi-byte sequence.
    if path.unsafe_get(i) == 47 {
      n = n + 1
    }
    i = i + 1
  }
  n
}

///|
/// Count segments, giving up as soon as the count exceeds `limit`.
///
/// A pattern without a catch-all matches only a path with exactly its own
/// segment count. Scanning the whole path just to learn it has too many
/// segments is the amplification a long request target uses to make every
/// candidate route pay for its full length; bailing out at `limit + 1`
/// separators caps that scan at the pattern's shape instead.
fn segment_count_at_most(path : StringView, limit : Int32) -> Int32? {
  if limit < 1 {
    return None
  }
  let len = path.length()
  let mut n = 1
  let mut i = 1
  while i < len {
    if path.unsafe_get(i) == 47 {
      n = n + 1
      if n > limit {
        return None
      }
    }
    i = i + 1
  }
  Some(n)
}

///|
/// The next slash, or the end of the current segment if it is last. Both
/// matching and capture extraction advance a cursor instead of rescanning the
/// prefix for each segment.
fn segment_end(path : StringView, start : Int32) -> Int32 {
  let mut end = start
  while end < path.length() && path.unsafe_get(end) != 47 {
    end = end + 1
  }
  end
}

///|
/// Check a canonical path without decoding or materializing any captures.
pub fn Pattern::matches(self : Pattern, path : StringView) -> Bool {
  if !self.dynamic {
    return path == self.canonical
  }
  if !path.has_prefix("/") {
    return false
  }
  let n = self.segments.length()
  if !self.has_catch_all {
    // Reject a shape mismatch without reading past the pattern's own length.
    match segment_count_at_most(path, n) {
      Some(count) => if count != n { return false }
      None => return false
    }
  }
  let mut start = 1
  for segment in self.segments {
    // A catch-all needs its own separator: "/files/" has an empty remainder,
    // while "/files" has no remainder at all. Do not scan the tail itself.
    if start > path.length() {
      return false
    }
    match segment {
      CatchAll(_) => return true
      Static(literal) => {
        let end = segment_end(path, start)
        if path[start:end] != literal {
          return false
        }
        start = end + 1
      }
      Dynamic(_) => {
        let end = segment_end(path, start)
        if end == start {
          return false
        }
        start = end + 1
      }
      Constrained(_, constraint) => {
        let end = segment_end(path, start)
        if end == start || !constraint.matches(path[start:end]) {
          return false
        }
        start = end + 1
      }
    }
  }
  true
}

///|
/// Match a canonical request path and return its captured parameters.
///
/// The path must already be canonical: static literals are stored canonicalized.
/// Only after every literal and required segment matches does the `decode~`
/// hook run, once per capture in pattern order. Returning `None` stops decoding
/// and rejects the match.
pub fn Pattern::match_path(
  self : Pattern,
  path : StringView,
  decode~ : (String) -> String? = s => Some(s),
) -> Array[(String, String)]? {
  if !self.matches(path) {
    return None
  }
  if !self.dynamic {
    return Some([])
  }
  let params : Array[(String, String)] = []
  let mut start = 1
  for segment in self.segments {
    let (name, end) = match segment {
      Static(literal) => {
        // Already matched, so the literal gives the exact width to skip.
        start = start + literal.length() + 1
        continue
      }
      Dynamic(name) => (name, segment_end(path, start))
      Constrained(name, _) => (name, segment_end(path, start))
      CatchAll(name) => (name, path.length())
    }
    match decode(path[start:end].to_owned()) {
      Some(value) => params.push((name, value))
      None => return None
    }
    start = end + 1
  }
  Some(params)
}

///|
test "static match" {
  let p = Pattern::compile("/users") catch { _ => fail("compile") }
  assert_true(p.matches("/users"))
  assert_false(p.matches("/users/"))
  assert_false(p.matches("/users/1"))
}

///|
test "dynamic match" {
  let p = Pattern::compile("/users/{id}") catch { _ => fail("compile") }
  assert_eq(p.match_path("/users/42"), Some([("id", "42")]))
  assert_eq(p.match_path("/users"), None)
  assert_eq(p.match_path("/users/"), None)
  assert_eq(p.match_path("/users/1/2"), None)
}

///|
test "catch all" {
  let p = Pattern::compile("/files/{path:*}") catch { _ => fail("compile") }
  assert_eq(p.match_path("/files/a/b/c"), Some([("path", "a/b/c")]))
  assert_eq(p.match_path("/files/"), Some([("path", "")]))
}

///|
test "trailing slash significant" {
  let p = Pattern::compile("/a/") catch { _ => fail("compile") }
  assert_true(p.matches("/a/"))
  assert_false(p.matches("/a"))
}

///|
test "pattern errors" {
  for bad in ["", "users", "/a/{}", "/a/{x:*}/b", "/a/{x"] {
    let r = Ok(Pattern::compile(bad)) catch { _ => Err(()) }
    assert_true(
      match r {
        Err(_) => true
        Ok(_) => false
      },
      msg=bad,
    )
  }
}

///|
test "decode hook" {
  let p = Pattern::compile("/a/{x}") catch { _ => fail("compile") }
  let dec = fn(s : String) { Some(s.to_upper()) }
  assert_eq(p.match_path("/a/b", decode=dec), Some([("x", "B")]))
}

///|
test "segments introspection" {
  let p = Pattern::compile("/a/{b}/c/{d:*}") catch { _ => fail("compile") }
  assert_eq(p.segments(), [
    Static("a"),
    Dynamic("b"),
    Static("c"),
    CatchAll("d"),
  ])
}

///|
test "trailing slash and empty segments" {
  let p = Pattern::compile("/a/") catch { _ => fail("compile") }
  assert_eq(p.match_path("/a/"), Some([]))
  assert_eq(p.match_path("/a"), None)
  assert_eq(p.match_path("/a//"), None)
}

///|
test "catch-all captures empty and nested remainders" {
  let p = Pattern::compile("/files/{path:*}") catch { _ => fail("compile") }
  assert_eq(p.match_path("/files/"), Some([("path", "")]))
  assert_eq(p.match_path("/files/a"), Some([("path", "a")]))
  assert_eq(p.match_path("/files/a/b/c"), Some([("path", "a/b/c")]))
  // `/files` has fewer segments than the pattern requires.
  assert_eq(p.match_path("/files"), None)
}

///|
test "multiple dynamic segments" {
  let p = Pattern::compile("/users/{id}/posts/{post}") catch {
    _ => fail("compile")
  }
  assert_eq(
    p.match_path("/users/7/posts/9"),
    Some([("id", "7"), ("post", "9")]),
  )
  assert_eq(p.match_path("/users/7/posts"), None)
  assert_eq(p.match_path("/users//posts/9"), None)
}

///|
test "precomputed static prefix and dynamic flag" {
  let p = Pattern::compile("/a/b/{c}") catch { _ => fail("compile") }
  assert_eq(p.static_prefix_len(), 2)
  assert_true(p.is_dynamic())
  let q = Pattern::compile("/a/b") catch { _ => fail("compile") }
  assert_eq(q.static_prefix_len(), 2)
  assert_false(q.is_dynamic())
}

///|
test "constrained dynamic segments match only their ASCII classes" {
  let p = Pattern::compile("/users/{id:\\d+}/tag/{name:\\w+}") catch {
    _ => fail("compile")
  }
  assert_eq(
    p.match_path("/users/42/tag/a_1"),
    Some([("id", "42"), ("name", "a_1")]),
  )
  assert_eq(p.match_path("/users/4x/tag/a"), None)
  assert_eq(p.match_path("/users/42/tag/a-b"), None)
  assert_eq(p.match_path("/users//tag/a"), None)
  assert_eq(p.segments(), [
    Static("users"),
    Constrained("id", Digits),
    Static("tag"),
    Constrained("name", Word),
  ])
  assert_true(p.is_dynamic())
  assert_eq(p.static_prefix_len(), 1)
  assert_true(p.matches("/users/7/tag/x"))
  assert_false(p.matches("/users/7/tag/-"))
  for
    bad in [
      "/a/{x:}", "/a/{x:[0-9]+}", "/a/{x:\\d++}", "/a/{:\\d+}", "/a/{x:\\d+:*}",
      "",
    ] {
    let rejected = try {
      ignore(Pattern::compile(bad))
      false
    } catch {
      _ => true
    }
    assert_true(rejected, msg=bad)
  }
}
