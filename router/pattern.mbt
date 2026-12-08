///|
/// One parsed path segment of a route pattern.
#derive(Eq, Debug)
pub(all) enum Segment {
  /// A literal segment that must match exactly.
  Static(String)
  /// A `{name}` segment that captures one path segment.
  Dynamic(String)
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
/// Syntax mirrors actix-web's `ResourceDef`:
/// - `/users` matches only `/users`;
/// - `/users/{id}` captures one non-empty segment;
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
        if !valid_name(inner) {
          raise BadParameter(part.to_owned())
        }
        segments.push(Segment::Dynamic(inner.to_owned()))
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
/// The view of path segment `index` in `path[1:].split("/")` semantics: the
/// bytes between the `index`-th and `(index+1)`-th slash.
fn segment_at(path : StringView, index : Int32) -> StringView {
  let len = path.length()
  let mut start = 1
  let mut seen = 0
  let mut i = 1
  while i < len {
    if path.unsafe_get(i) == 47 {
      if seen == index {
        return path.unsafe_view(start~, end=i)
      }
      seen = seen + 1
      start = i + 1
    }
    i = i + 1
  }
  path.unsafe_view(start~, end=len)
}

///|
/// The byte offset where path segment `index` begins (in `path` coordinates).
///
/// Used only by the catch-all branch, which needs the remainder of the path as
/// one view rather than a concatenation of segments.
fn segment_start(path : StringView, index : Int32) -> Int32 {
  let len = path.length()
  let mut start = 1
  let mut seen = 0
  let mut i = 1
  while i < len {
    if path.unsafe_get(i) == 47 {
      if seen == index {
        return start
      }
      seen = seen + 1
      start = i + 1
    }
    i = i + 1
  }
  start
}

///|
/// Match this pattern against a request path.
///
/// `path` must already be canonical (`web.canonicalize_path`): static literals
/// are stored canonicalized, so a raw spelling would compare unequal. The
/// `decode~` hook decodes each capture exactly once.
///
/// Returns the captured parameters (name -> value) when the path matches.
/// A non-match allocates nothing: the old version built a fresh array of
/// substrings for every pattern it tried, which dominated routing cost.
pub fn Pattern::match_path(
  self : Pattern,
  path : StringView,
  decode~ : (String) -> String? = s => Some(s),
) -> Array[(String, String)]? {
  if !path.has_prefix("/") {
    return None
  }
  let segments = self.segments
  let n = segments.length()
  if self.has_catch_all {
    // `compile` never yields an empty segment list, so `n >= 1`; guard anyway
    // so a hand-built Pattern cannot underflow. A catch-all needs the path to
    // reach its own segment (`/files/` matches `/files/{p:*}` with `p = ""`),
    // which is exactly `count >= n`; `/files` must not match.
    let count = segment_count(path)
    if n == 0 || count < n {
      return None
    }
  } else {
    // Reject a shape mismatch without reading past the pattern's own length.
    match segment_count_at_most(path, n) {
      Some(count) => if count != n { return None }
      None => return None
    }
  }
  let params : Array[(String, String)] = []
  for i in 0..<n {
    let actual = segment_at(path, i)
    match segments[i] {
      Static(literal) => if actual != literal { return None }
      Dynamic(name) => {
        if actual.length() == 0 {
          return None
        }
        let decoded = match decode(actual.to_owned()) {
          Some(v) => v
          None => return None
        }
        params.push((name, decoded))
      }
      CatchAll(name) => {
        // Everything from this segment to the end, as one view. The count is
        // known to be `>= n` here, so `i` addresses a real segment and the
        // remainder is never a synthetic empty string.
        let remainder = path[segment_start(path, i):].to_owned()
        let decoded = match decode(remainder) {
          Some(v) => v
          None => return None
        }
        params.push((name, decoded))
      }
    }
  }
  Some(params)
}

///|
/// Convenience for a plain, undecoded match.
pub fn Pattern::matches(self : Pattern, path : StringView) -> Bool {
  self.match_path(path) is Some(_)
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
